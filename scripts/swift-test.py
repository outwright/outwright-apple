#!/usr/bin/env python3
# SPDX-FileCopyrightText: Outwright contributors
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Swift unit tests per test target, through the result records (scripts/testrecord.py).

scripts/swift-test.py [--package-path DIR] [--filter REGEX | --all | --coverage]

A test target's inputs are its own path, the paths of every target it depends on transitively,
Package.swift and Package.resolved; for a target of the closed package also the open targets it
imports (and theirs) and the open Package.swift and Package.resolved. A target whose inputs passed
before is not run again. Without --filter the targets left run as one swift test (fuzz suites
skipped) and each is recorded on success; the output goes to .build/test-results/swift-<package>.log
as well. With --filter, when every test target of the package has a record, nothing runs;
otherwise the filtered swift test runs and records nothing. Exit 0 when every target asked for
passed, now or before. A compiler warning in this repository's code fails the run as an error
would: the packages treat warnings as errors, but the compiler lets some through (an isolation
warning it downgraded from an error).
--all runs every test target, passed before or not. --coverage is --all with code coverage on, and
writes the line coverage per module of the package (fakes left out), weakest first, to
.build/coverage/swift-<package>.txt.
"""

import argparse
import json
import os
import re
import subprocess
import sys

import testrecord as tr


def closure(targets, name, seen=None):
    seen = seen if seen is not None else set()
    if name in seen or name not in targets:
        return seen
    seen.add(name)
    for d in targets[name]["deps"]:
        if not d.startswith("open:"):
            closure(targets, d, seen)
    return seen


def inputs(pkg, targets, open_targets, name):
    prefix = "" if pkg == "." else pkg + "/"
    paths = {prefix + "Package.swift", prefix + "Package.resolved"}
    members = closure(targets, name)
    for m in members:
        paths.add(prefix + targets[m]["path"])
    if pkg != ".":
        paths |= {"Package.swift", "Package.resolved"}
        for m in members:
            for d in targets[m]["deps"]:
                if d.startswith("open:"):
                    for o in closure(open_targets, d[5:]):
                        paths.add(open_targets[o]["path"])
    return sorted(paths)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--package-path", default=".")
    ap.add_argument("--filter")
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--coverage", action="store_true")
    args = ap.parse_args()
    pkg = os.path.normpath(args.package_path)
    os.chdir(tr.ROOT)
    targets = tr.swift_targets(pkg)
    open_targets = targets if pkg == "." else tr.swift_targets(".")
    label = "open" if pkg == "." else pkg.lower()
    tests = sorted(n for n, t in targets.items() if t["type"] == "test")
    fps = {n: tr.fingerprint(inputs(pkg, targets, open_targets, n)) for n in tests}
    key = lambda n: f"swift-{label}-{n}"
    every = args.all or args.coverage
    stale = [n for n in tests if every or not tr.passed(key(n), fps[n])]

    log = os.path.join(tr.RESULTS, f"swift-{label}.log")
    os.makedirs(tr.RESULTS, exist_ok=True)
    cmd = ["swift", "test", "--skip", "FuzzTests", "--package-path", pkg]
    if args.coverage:
        cmd.append("--enable-code-coverage")

    if args.filter:
        if not stale:
            print("swift-test: passed before on this code")
            return 0
        return run(cmd + ["--filter", args.filter], log, [], None, fps, key)

    for n in tests:
        if n not in stale:
            print(f"swift-test: {n} passed before on this code")
    if not stale:
        return 0
    code = run(cmd + ["--filter", "^(" + "|".join(stale) + ")\\."], log, stale, stale, fps, key)
    if code == 0 and args.coverage:
        return coverage(pkg, label, tests)
    return code


def coverage(pkg, label, tests):
    """Line coverage per module of the package from every test bundle's profile (SwiftPM's own
    summary covers only its first bundle). Tests and fakes are left out."""
    codecov = subprocess.run(["swift", "test", "--package-path", pkg, "--show-codecov-path"],
                             check=True, capture_output=True, text=True).stdout.strip()
    products = os.path.dirname(os.path.dirname(codecov))
    objects = []
    for n in tests:
        binary = os.path.join(products, f"{n}.xctest", "Contents", "MacOS", n)
        if os.path.exists(binary):
            objects += [binary] if not objects else ["-object", binary]
    if not objects:
        print(f"swift-test: no test bundle found under {products} for the coverage", flush=True)
        return 1
    data = json.loads(subprocess.run(
        ["xcrun", "llvm-cov", "export", "-summary-only", "-instr-profile",
         os.path.join(products, "codecov", "default.profdata"), *objects],
        check=True, capture_output=True, text=True).stdout)
    root = os.path.realpath(pkg)
    modules = {}
    for f in data["data"][0]["files"]:
        parts = os.path.relpath(os.path.realpath(f["filename"]), root).split(os.sep)
        if len(parts) < 3 or parts[0] != "Sources" or "Fakes" in parts[1]:
            continue
        lines = f["summary"]["lines"]
        covered, count = modules.get(parts[1], (0, 0))
        modules[parts[1]] = (covered + lines["covered"], count + lines["count"])
    os.makedirs(os.path.join(".build", "coverage"), exist_ok=True)
    with open(os.path.join(".build", "coverage", f"swift-{label}.txt"), "w", encoding="utf-8") as out:
        for name, (covered, count) in sorted(modules.items(), key=lambda m: m[1][0] / max(m[1][1], 1)):
            out.write(f"{100 * covered / max(count, 1):6.1f}%  {name} ({covered}/{count} lines)\n")
        covered, count = sum(c for c, _ in modules.values()), sum(n for _, n in modules.values())
        out.write(f"{100 * covered / max(count, 1):6.1f}%  total ({covered}/{count} lines)\n")
    return 0


ANSI = re.compile(r"\x1b\[[0-9;]*m|\x1b\]8;;[^\x1b]*\x1b\\")


def warning_in_repo(line):
    """The compiler warning on line, when it is about a file of this repository (not a dependency)."""
    plain = ANSI.sub("", line).strip()
    if ": warning: " not in plain or not plain.startswith(tr.ROOT + os.sep):
        return None
    rel = plain[len(tr.ROOT) + 1:]
    return None if rel.startswith(".build" + os.sep) else rel


def run(cmd, log, record_names, _unused, fps, key):
    print("swift-test: " + " ".join(cmd), flush=True)
    with open(log, "w", encoding="utf-8") as lf:
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
        warnings = []
        for line in p.stdout:
            sys.stdout.write(line)
            lf.write(line)
            w = warning_in_repo(line)
            if w and w not in warnings:
                warnings.append(w)
        code = p.wait()
    if warnings:
        print(f"swift-test: {len(warnings)} compiler warnings, which fail the run:", flush=True)
        for w in warnings:
            print("  " + w, flush=True)
        if code == 0:
            code = 1
    if code != 0:
        print(f"swift-test: FAILED, the output is in {log}", flush=True)
        return code
    for n in record_names:
        tr.record(key(n), fps[n])
    return 0


if __name__ == "__main__":
    sys.exit(main())
