#!/usr/bin/env python3
# SPDX-FileCopyrightText: Outwright contributors
# SPDX-License-Identifier: MIT OR Apache-2.0
"""make test: every unit test and every check, once, on the tree as it is.

scripts/test.py [--all | --coverage] [--swift-package DIR]... [--go-module DIR]... [--module DIR]... [--check CMD]...

Runs, on the tree as it is (its uncommitted changes and new files included):
  - gofmt, then the Go modules side by side: engine/ when it is here (go vet with the fuzz tag,
    for Linux and for Windows, then go test), each --go-module (go vet with the fuzz tag, go test)
    and make test in each --module.
  - Each --check, a command run first (the Makefile passes them).
  - Swift: every test target of the package here and of each --swift-package
    (scripts/swift-test.py, fuzz suites skipped, a compiler warning fails), then make lint.
Fuzz tests and the race detector are runs of their own (make fuzz, make test-race).
Code that already passed is not run again: the whole tree's fingerprint (scripts/testrecord.py) is
recorded when everything passes, and the same tree prints "test: passed before on this code" and
ends at once; the Swift targets keep records of their own, and Go's test cache skips a package
whose code and inputs are unchanged. At most TEST_SLOTS runs (two by default) go at a time on one
machine (locks in ~/Library/Caches, or ~/.cache): another waits for a slot instead of slowing them
down. Off a Mac the Swift half is skipped with a line saying so, and nothing is recorded. The last
line says how long the run took, passed or failed. DRY=1 prints the commands and runs nothing.
--all (make test ALL=YES) runs everything again, records and Go's test cache aside. --coverage
(make coverage) is --all with line coverage on: the same tests, then the coverage per Go package
and per Swift module, weakest first; the figures and the Go logs stay in .build/coverage/.
"""

import argparse
import fcntl
import glob
import os
import re
import shutil
import subprocess
import sys
import time

import testrecord

DRY = os.environ.get("DRY") == "1"
COVERAGE = os.path.join(".build", "coverage")


def out(*cmd, cwd=None):
    return subprocess.run(cmd, cwd=cwd, check=True, capture_output=True, text=True).stdout


def shell(cmd, cwd=".", env=None):
    print(f"test: ({cwd}) {cmd}", flush=True)
    return None if DRY else subprocess.Popen(cmd, cwd=cwd, shell=True, env=env)


def wait(procs):
    ok = True
    for p in procs:
        if p is not None and p.wait() != 0:
            ok = False
    return ok


def lock_paths():
    if sys.platform == "darwin":
        caches = os.path.expanduser("~/Library/Caches")
    else:
        caches = os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache")
    os.makedirs(caches, exist_ok=True)
    slots = max(1, int(os.environ.get("TEST_SLOTS", "2")))
    return [os.path.join(caches, f"outwright-test.{n}.lock") for n in range(slots)]


def take_slot():
    """One of the slots, held until the run exits; waits while every slot is taken."""
    locks = [open(path, "w") for path in lock_paths()]
    said = False
    while True:
        for lock in locks:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return lock
            except BlockingIOError:
                continue
        if not said:
            print(f"test: {len(locks)} other runs are going; waiting for one to end", flush=True)
            said = True
        time.sleep(2)


def run(args):
    fp = testrecord.fingerprint(["."])
    every = args.all or args.coverage
    if not every and testrecord.passed("test", fp):
        print("test: passed before on this code")
        return True
    mac = bool(shutil.which("swift"))

    go_dirs = [d for d in ["engine", *args.go_module] if os.path.isdir(d)]
    bad = out("gofmt", "-l", *go_dirs).split() if go_dirs else []
    if bad:
        print("test: gofmt needed: " + " ".join(bad))
        return False

    ok = True
    for cmd in args.check:
        ok = wait([shell(cmd)]) and ok

    if every:
        # go vet ignores the test flags; make test in a module passes them on to its go test.
        os.environ["GOFLAGS"] = (os.environ.get("GOFLAGS", "") + " -count=1").strip()
    if args.coverage and not DRY:
        shutil.rmtree(COVERAGE, ignore_errors=True)
        os.makedirs(COVERAGE)

    go = []
    if os.path.isdir("engine"):
        go.append(("engine", "go vet -tags fuzz ./... && GOOS=linux CGO_ENABLED=0 go vet ./... "
                             "&& GOOS=windows CGO_ENABLED=0 go vet ./... && go test ./..."))
    go += [(d, "go vet -tags fuzz ./... && go test ./...") for d in args.go_module if os.path.isdir(d)]
    go += [(d, "make test") for d in args.module if os.path.isdir(d)]
    procs = []
    for d, cmd in go:
        env = None
        if args.coverage:
            # Every test counts for every package of its module it runs, not only for its own.
            env = dict(os.environ, GOFLAGS=os.environ["GOFLAGS"] + " -cover -coverpkg=./..."
                       f" -coverprofile={os.path.abspath(go_profile(d))}")
            cmd = f"({cmd}) >{os.path.abspath(go_log(d))} 2>&1"
        procs.append(shell(cmd, d, env))
    if args.coverage and not DRY:
        for (d, _), p in zip(go, procs):
            if p.wait() != 0:
                print(f"test: the {d} tests FAILED (log: {go_log(d)}):", flush=True)
                with open(go_log(d), encoding="utf-8", errors="replace") as f:
                    for line in [l for l in f if re.match(r"(FAIL|--- FAIL|panic:|.*\.go:\d+:)", l)][:30]:
                        print("  " + line.rstrip(), flush=True)
    ok = wait(procs) and ok

    if mac:
        for pkg in [".", *args.swift_package]:
            if os.path.isdir(pkg):
                mode = " --coverage" if args.coverage else " --all" if args.all else ""
                ok = wait([shell(f"scripts/swift-test.py --package-path {pkg}{mode}")]) and ok
        ok = wait([shell("make lint")]) and ok
    else:
        print("test: the Swift half needs a Mac and did not run")

    if args.coverage and not DRY:
        report([d for d, _ in go])
    if ok and mac and not DRY:
        if testrecord.fingerprint(["."]) == fp:
            testrecord.record("test", fp)
        else:
            print("test: the tree changed during the run; not recorded", flush=True)
    return ok


def go_log(d):
    return os.path.join(COVERAGE, "go-" + d.replace("/", "-") + ".log")


def go_profile(d):
    return os.path.join(COVERAGE, "go-" + d.replace("/", "-") + ".out")


# Packages that are no product code: commands, fakes, the wait helpers, generators, the build
# checks that only import, and the e2e build's support.
TOOLING = {"cmd", "fakes", "fake", "wait", "genzones", "check", "mobilecheck", "e2e", "mobilee2e"}


def go_coverage(profile):
    """(percent, package) per package of a merged profile, and the statements covered and counted
    in all of them: a statement block is covered when any test binary ran it."""
    blocks = {}
    for line in open(profile, encoding="utf-8"):
        m = re.match(r"(.+):(\d+\.\d+,\d+\.\d+) (\d+) (\d+)$", line.strip())
        if m:
            key = (m.group(1), m.group(2))
            stmts, ran = blocks.get(key, (int(m.group(3)), False))
            blocks[key] = (stmts, ran or int(m.group(4)) > 0)
    pkgs = {}
    for (path, _), (stmts, ran) in blocks.items():
        pkg = os.path.dirname(path)
        if TOOLING & set(pkg.split("/")) or pkg.endswith("test"):
            continue
        covered, count = pkgs.get(pkg, (0, 0))
        pkgs[pkg] = (covered + (stmts if ran else 0), count + stmts)
    rows = sorted((100 * c / max(n, 1), p) for p, (c, n) in pkgs.items())
    covered, count = sum(c for c, _ in pkgs.values()), sum(n for _, n in pkgs.values())
    return rows, covered, count


def report(go_dirs):
    """The coverage per Go package (from each module's merged profile) and per Swift module
    (written by swift-test.py), weakest first."""
    for d in go_dirs:
        rows, covered, count = go_coverage(go_profile(d)) if os.path.exists(go_profile(d)) else ([], 0, 0)
        table = os.path.join(COVERAGE, "go-" + d.replace("/", "-") + ".txt")
        with open(table, "w", encoding="utf-8") as f:
            for pct, pkg in rows:
                f.write(f"{pct:6.1f}%  {pkg}\n")
            f.write(f"{100 * covered / max(count, 1):6.1f}%  total ({covered}/{count} statements)\n")
    print()
    for table in sorted(glob.glob(os.path.join(COVERAGE, "*.txt"))):
        print(f"== {os.path.basename(table)[:-4]}")
        print(open(table, encoding="utf-8").read())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--swift-package", action="append", default=[])
    ap.add_argument("--go-module", action="append", default=[])
    ap.add_argument("--module", action="append", default=[])
    ap.add_argument("--check", action="append", default=[])
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--coverage", action="store_true")
    args = ap.parse_args()
    os.chdir(testrecord.ROOT)
    lock = take_slot()  # noqa: F841 (held while the run goes)
    began = time.monotonic()
    ok = run(args)
    took = round(time.monotonic() - began)
    print(f"test: passed in {took} s" if ok else f"test: FAILED after {took} s", flush=True)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
