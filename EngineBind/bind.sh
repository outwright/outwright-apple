#!/usr/bin/env bash
# SPDX-FileCopyrightText: Outwright contributors
# SPDX-License-Identifier: MIT OR Apache-2.0
#
# gomobile bind without the network, run in the Go module that binds (the current directory) with
# gomobile's own arguments. gomobile builds in a module of its own and makes that module's go.sum
# afresh with go mod tidy, which looks up every module of its graph not looked up on this computer
# before in the checksum database (sum.golang.org): one dropped connection there fails the bind.
# So that module's graph is loaded here first, with the same requirements, checked against the
# checksum database as always and tried again when the network fails; gomobile then runs with the
# module proxy and the checksum database off, on the module cache those checks filled.
#
#   EngineBind/bind.sh -target=ios -o <dir>/Engine.xcframework ./mobile/app
set -euo pipefail

fail() { echo "bind.sh: $*" >&2; exit 1; }

# <what> <command...>: the command, tried three times when it fails (the network).
tries() {
    local what=$1 n
    shift
    for n in 1 2 3; do
        "$@" && return 0
        ((n == 3)) || echo "bind.sh: $what failed, trying again" >&2
        ((n == 3)) || sleep 5
    done
    fail "$what failed three times"
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# This module's own modules, checked against its go.sum.
tries "downloading this module's modules" go mod download

# The module gomobile writes (golang.org/x/mobile/cmd/gomobile, getModuleVersions): every module of
# this one's graph required at its version, and each replaced one replaced as here, the local ones
# by their directory and with no version, so the replacement holds whichever version is selected.
edits=()
while IFS='|' read -r path version replacement local; do
    if [[ -n $replacement ]]; then
        [[ -n $local ]] && edits+=("-replace=$path=$local") || edits+=("-replace=$path=$replacement")
        [[ -z $version ]] || edits+=("-require=$path@$version")
    elif [[ -z $version ]]; then
        edits+=("-replace=$path=$local")
    else
        edits+=("-require=$path@$version")
    fi
done < <(go list -m -f '{{.Path}}|{{.Version}}|{{with .Replace}}{{if .Version}}{{.Path}}@{{.Version}}{{else}}{{.Path}}{{end}}{{end}}|{{with .Replace}}{{if not .Version}}{{.Dir}}{{end}}{{else}}{{if not .Version}}{{.Dir}}{{end}}{{end}}' all)
[[ ${#edits[@]} -gt 0 ]] || fail "this module has no modules to bind with"
go_version=$(go env GOVERSION)
go_version=${go_version#go}
(
    cd "$work"
    go mod init gobind >/dev/null 2>&1
    go mod edit -go="$go_version" "${edits[@]}"
)

# The packages bound, gomobile's arguments that are no flag (nor a flag's value), by import path.
packages=()
skip=0
for arg in "$@"; do
    if ((skip)); then skip=0; continue; fi
    case "$arg" in
        -o|-tags|-ldflags|-gcflags|-bundleid|-prefix|-javapkg|-classpath|-bootclasspath|-iosversion|-androidapi|-target)
            skip=1 ;;
        -*) ;;
        *) packages+=("$(go list "$arg")") ;;
    esac
done
[[ ${#packages[@]} -gt 0 ]] || fail "no package to bind"
# The code gomobile generates imports them and x/mobile's bind runtime; go mod tidy over the same
# imports writes the same go.sum, every module checked against the checksum database.
{
    echo "package gobind"
    echo
    for package in "${packages[@]}" golang.org/x/mobile/bind golang.org/x/mobile/bind/seq; do
        echo "import _ \"$package\""
    done
} >"$work/gobind.go"
tries "checking the bind's modules" go -C "$work" mod tidy

# Everything gomobile's go mod tidy needs is in the module cache and was checked, so it runs with
# no proxy and no checksum database to reach.
GOPROXY=off GOSUMDB=off gomobile bind "$@"
