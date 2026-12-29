#!/usr/bin/env python3
# SPDX-FileCopyrightText: Outwright contributors
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Result records: a test run that passed on some code is remembered, so the same code is never
tested again.

fingerprint(paths) is a sha256 over the committed state of the paths (git ls-files -s) and the
content of every uncommitted and untracked file under them, sorted; a path that does not exist
counts as empty. The go, swift and Xcode versions and the environment that changes results
(OUTWRIGHT_TEST_WAIT, GOFLAGS, ...) are part of it. record(key, fp) writes the fingerprint to .build/test-results/<key>.passed and
passed(key, fp) asks whether the last passing run had the same one. .build/ is git-ignored, so
every session of a worktree sees the same records. A failed or interrupted run never records.
Outside a git checkout (a copy of the tree, as CI runs on) there are no records: every
run runs everything.

Also the Swift package's target graph (swift_targets, dependents), which scripts/test.py and
scripts/swift-test.py read.
"""

import hashlib
import json
import os
import subprocess

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
IN_GIT = subprocess.run(["git", "rev-parse", "--show-toplevel"], cwd=ROOT, capture_output=True,
                        text=True).stdout.strip() == ROOT
RESULTS = os.path.join(ROOT, ".build", "test-results")


def out(*cmd, cwd=None):
    return subprocess.run(cmd, cwd=cwd, check=True, capture_output=True, text=True).stdout


ENV_KEYS = ("OUTWRIGHT_TEST_WAIT", "GOFLAGS", "GOOS", "GOARCH", "CGO_ENABLED", "DEVELOPER_DIR")


def _version(*cmd):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
        return (r.stdout + r.stderr).strip()
    except (OSError, subprocess.SubprocessError):
        return "<absent>"


def toolchain():
    """The tools and the environment that change a result besides the code: go, swift, Xcode."""
    parts = [_version("go", "version"), _version("swift", "--version"), _version("xcodebuild", "-version")]
    parts += [f"{k}={os.environ.get(k, '')}" for k in ENV_KEYS]
    return "\n".join(parts)


def fingerprint(paths):
    if not IN_GIT:
        return None
    paths = sorted(set(paths))
    h = hashlib.sha256()
    h.update(toolchain().encode() + b"\0")
    h.update(out("git", "ls-files", "-s", "--", *paths, cwd=ROOT).encode())
    changed = set(out("git", "diff", "--name-only", "HEAD", "--", *paths, cwd=ROOT).split("\n"))
    changed |= set(out("git", "ls-files", "--others", "--exclude-standard", "--", *paths, cwd=ROOT).split("\n"))
    for name in sorted(n for n in changed if n):
        full = os.path.join(ROOT, name)
        h.update(b"\0" + name.encode() + b"\0")
        if os.path.isfile(full) and not os.path.islink(full):
            with open(full, "rb") as f:
                for chunk in iter(lambda: f.read(1 << 20), b""):
                    h.update(chunk)
        else:
            h.update(b"<absent>")
    return h.hexdigest()


def _file(key):
    return os.path.join(RESULTS, key + ".passed")


def passed(key, fp):
    if fp is None:
        return False
    try:
        with open(_file(key), encoding="utf-8") as f:
            return f.read().strip() == fp
    except OSError:
        return False


def record(key, fp):
    if fp is None:
        return
    os.makedirs(RESULTS, exist_ok=True)
    with open(_file(key), "w", encoding="utf-8") as f:
        f.write(fp + "\n")


def swift_targets(pkg_dir):
    d = json.loads(out("swift", "package", "dump-package", cwd=os.path.join(ROOT, pkg_dir)))
    targets = {}
    for t in d["targets"]:
        deps = set()
        for dep in t["dependencies"]:
            kind, val = next(iter(dep.items()))
            name = val[0]
            if kind == "product" and val[1] != "Outwright":
                continue  # a third-party product: Package.resolved covers it
            deps.add(("open:" if kind == "product" else "") + name)
        default = ("Tests/" if t["type"] == "test" else "Sources/") + t["name"]
        targets[t["name"]] = {"type": t["type"], "path": t.get("path") or default, "deps": deps}
    return targets


def dependents(targets, seeds):
    """Every target that is a seed or depends on one, transitively."""
    hit = set(seeds)
    grew = True
    while grew:
        grew = False
        for name, t in targets.items():
            if name not in hit and t["deps"] & hit:
                hit.add(name)
                grew = True
    return hit
