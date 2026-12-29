# SPDX-FileCopyrightText: Outwright contributors
# SPDX-License-Identifier: MIT OR Apache-2.0
#
# Every build and test runs through make:
#
#   make test        every test, and nothing built that a test does not need: make test-go and
#                    make test-swift (only make test-go off the Mac)
#   make test-go     the Go engine's tests, gofmt and go vet (also for Linux and Windows)
#                    (PKG=./client/mcp RUN=Name, or CLOSED_PKG=: only those tests)
#   make test-swift  the Swift packages' unit tests in Debug, and make lint; the results are kept
#                    per test target, so a target whose code passed before is not run again
#   make lint        SwiftLint: the product rules, and the tests' rule that no test touches the
#                    clock outside the wait helpers
#   make fuzz        the fuzz tests, never in make test: each Go fuzz test fuzzed for FUZZTIME
#                    (default 10s) and the Swift FuzzTests suites (PKG=, CLOSED_PKG=, RUN=
#                    narrow the Go half, FILTER= the Swift half)
#   make test-perf   every read and the owner's changes timed on a ready-made mailbox of 250,000
#                    messages against one of 2,500: one that grows with the mailbox, or a change
#                    that waits for sync, fails (not in make test)
#   make test-snappy every action of the user's timed against a held world: one that takes over
#                    25 ms to answer fails (not in make test; in make ci)
#   make build       everything built: both packages with their tests, the engine bound for the phone, the iOS app with its
#                    extension for the simulator and the Mac app (the open build's with the open
#                    daemon and CLI in it, make mac-helpers), and the engine bound for iOS as a check
#   make ci          make build, make test and make test-optimized: what CI runs, the last check
#
# make test-optimized runs every unit test again built optimized, as the App Store build is: some
# compiler faults show only there. It is slow (the whole package optimized), so only make ci runs it.
#
# The maintainer's own targets (the end-to-end tests, the phone, releases) live in private.mk,
# which is not published; where it exists, these targets also cover the closed package (Closed/)
# and the closed engine (Closed/engine/), and build the full app (App/full.yml) beside the open
# one (App/open.yml).

.PHONY: build lint test coverage fuzz fuzz-go fuzz-swift test-go test-perf test-snappy test-race test-race-go test-race-swift test-swift test-optimized ci engine-cross engine-ios engine-mobile daemon daemon-open mac-helpers contract-update

# A -count in the environment turns Go's test cache off, and a run of code that passed before is cached.
unexport GOFLAGS

CLOSED := $(wildcard Closed/Package.swift)

# When this make began: make fuzz ends by saying how long it took (make test says it itself).
STARTED := $(shell date +%s)
took = $$(( $$(date +%s) - $(STARTED) )) s
# The Go engine's open module, where it is here (below).
ENGINE := $(wildcard engine/go.mod)
# The app's builds: the open one, then the full one where its spec exists, so the Xcode project
# left behind (App/Outwright.xcodeproj) is the full build's.
BUILDS := open $(if $(wildcard App/full.yml),full)
# The fuzz tests are no unit tests: the Swift ones are the suites named FuzzTests, skipped by every
# unit run, and the Go ones are in files built with the fuzz tag only (make fuzz).
SKIP_FUZZ := --skip FuzzTests
FUZZTIME ?= 10s

# The Swift packages' unit tests and SwiftLint. PACKAGE runs one package only (. the open one,
# Closed the closed one), FILTER only the suites it matches (in the open package unless PACKAGE
# says otherwise), both without lint:
#   make test-swift FILTER=MessageListTests PACKAGE=Closed
test-swift:
ifneq ($(FILTER)$(PACKAGE),)
	scripts/swift-test.py --package-path "$(or $(PACKAGE),.)" $(if $(FILTER),--filter "$(FILTER)")
else
	scripts/swift-test.py --package-path .
	$(if $(CLOSED),scripts/swift-test.py --package-path Closed)
	$(MAKE) lint
endif

# SwiftLint over both packages: the product rules (.swiftlint.yml) and the tests' (.swiftlint-tests.yml).
lint:
	scripts/device-wording-check.py . $(CLOSED:/Package.swift=)
	swiftlint lint --strict --quiet
	$(if $(CLOSED),cd Closed && swiftlint lint --strict --quiet)
	swiftlint lint --strict --quiet --config .swiftlint-tests.yml
	$(if $(CLOSED),cd Closed && swiftlint lint --strict --quiet --config .swiftlint-tests.yml)

# make test: every unit test and check, once, before a change reaches main (scripts/test.py).
# The closed package and engine where they are here; private.mk adds its checks and modules.
# Code that passed before is not run again (ALL=YES runs it all); the last line says how long it took.
# On a system with no Swift (a Linux machine developing the engine) the Swift half is left out, with
# a line saying so.
TEST_ARGS = $(if $(CLOSED),--swift-package Closed) $(if $(ENGINE_CLOSED),--go-module Closed/engine)
test:
	scripts/test.py $(TEST_ARGS) $(if $(filter YES,$(ALL)),--all)

# make test ALL=YES with line coverage on, then the coverage per Go package and per Swift module,
# weakest first; the figures stay in .build/coverage/.
coverage:
	scripts/test.py $(TEST_ARGS) --coverage

# CI runs the halves itself, beside its own checks.
ci: build test-go test-swift test-optimized

build: engine-mobile $(if $(ENGINE),engine-ios)
	swift build --build-tests
	$(if $(CLOSED),swift build --build-tests --package-path Closed)
	@for build in $(BUILDS); do \
		echo "[build] the iOS app, $$build build"; \
		xcodegen generate --spec App/$$build.yml --quiet || exit 1; \
		xcodebuild build -project App/Outwright.xcodeproj -scheme Outwright \
			-destination 'generic/platform=iOS Simulator' -derivedDataPath .build/xcode-$$build \
			CODE_SIGNING_ALLOWED=NO ARCHS=arm64 OUTWRIGHT_VERSION=$(OUTWRIGHT_VERSION) -quiet || exit 1; \
		echo "[build] the Mac app, $$build build"; \
		xcodebuild build -project App/Outwright.xcodeproj -scheme OutwrightMac \
			-destination 'generic/platform=macOS' -derivedDataPath .build/xcode-$$build \
			CODE_SIGNING_ALLOWED=NO ARCHS=arm64 OUTWRIGHT_DEVELOPMENT_OVERRIDES=YES OUTWRIGHT_VERSION=$(OUTWRIGHT_VERSION) -quiet || exit 1; \
	done
	@echo "[build] the open daemon and CLI into the open Mac app"
	$(MAKE) --no-print-directory daemon-open
	$(MAKE) --no-print-directory mac-helpers APP=.build/xcode-open/Build/Products/Debug/Outwright.app \
		DAEMON=.build/engine-open/outwrightd CLI=.build/engine-open/outwright

# Every unit test built optimized (above).
test-optimized:
	swift test -c release -Xswiftc -enable-testing $(SKIP_FUZZ)
	$(if $(CLOSED),swift test -c release -Xswiftc -enable-testing $(SKIP_FUZZ) --package-path Closed)

# The Go engine: the open module engine/ and, where it exists, the closed one, Closed/engine/. The
# engine is published as a repository of its own, so make test runs its tests only where engine/
# is here (ENGINE, above). go vet type-checks the open module for Linux and Windows too (make
# engine-cross).
ENGINE_CLOSED := $(wildcard Closed/engine/go.mod)

test-race-swift:
	swift test $(SKIP_FUZZ) --sanitize=thread --build-path .build/tsan
	$(if $(CLOSED),swift test $(SKIP_FUZZ) --package-path Closed --sanitize=thread --build-path Closed/.build/tsan)

# The fuzz tests (above): make fuzz before a change to an interface reaches main. A failure does
# not end the run: every fuzz test runs, and the last lines say what failed.
fuzz:
	@trap 'exit 130' INT; swift=; go=; \
		$(MAKE) fuzz-swift || swift=" Swift"; $(MAKE) fuzz-go || go=" Go"; \
		if [ -z "$$swift$$go" ]; then echo "fuzz: passed in $(took)"; \
		else echo "fuzz: FAILED after $(took):$$swift$$go"; exit 1; fi

fuzz-swift:
	@trap 'exit 130' INT; failed=; \
	swift test --filter '$(or $(FILTER),FuzzTests)' || failed="open"; \
	$(if $(CLOSED),swift test --package-path Closed --filter '$(or $(FILTER),FuzzTests)' || failed="$$failed closed";) \
	if [ -n "$$failed" ]; then echo "fuzz failed in the Swift packages: $$failed"; exit 1; fi

ifeq ($(ENGINE),)
test-go:
	@echo "test-go: no engine/ in this tree, its tests run in outwright-engine"
test-perf:
	@echo "test-perf: no engine/ in this tree, its tests run in outwright-engine"
test-snappy:
	@echo "test-snappy: no engine/ in this tree, its tests run in outwright-engine"
test-race: test-race-swift
	@echo "test-race: no engine/ in this tree, its tests run in outwright-engine"
test-race-go:
	@echo "test-race-go: no engine/ in this tree, its tests run in outwright-engine"
fuzz-go:
	@echo "fuzz-go: no engine/ in this tree, its tests run in outwright-engine"
else
# Each Go fuzz test of the packages given (all by default) fuzzed for FUZZTIME, one at a time as
# go test requires: $(call fuzz_module,<dir>,<packages>). One that fails is noted in failed and
# the rest still run; so is a package whose tests do not build. go test writes the input that
# failed into the package's testdata; it is moved to the same path under .build/fuzz-failed, so a
# run leaves nothing in the tree, and noted in inputs. Copied back, it is a regression case.
fuzz_module = list=$$(cd $(1) && go test -tags fuzz -list '$(or $(RUN),^Fuzz)' $(2)) \
		|| { printf '%s\n' "$$list"; failed="$$failed $(1):build"; }; \
	for t in $$(printf '%s\n' "$$list" \
		| awk '/^Fuzz/ { f[n++] = $$1 } /^ok/ { for (i = 0; i < n; i++) print $$2 ":" f[i]; n = 0 }'); do \
		corpus=$$(cd $(1) && go list -f '{{.Dir}}' "$${t%:*}")/testdata/fuzz/$${t\#\#*:}; \
		had=" $$(ls "$$corpus" 2>/dev/null | tr '\n' ' ')"; \
		(cd $(1) && go test -tags fuzz -run '^$$' -fuzz "^$${t\#\#*:}$$" -fuzztime $(FUZZTIME) "$${t%:*}") && continue; \
		failed="$$failed $$t"; \
		for f in "$$corpus"/*; do \
			case "$$had" in *" $${f\#\#*/} "*) continue;; esac; \
			[ -f "$$f" ] || continue; \
			to=.build/fuzz-failed/$${f\#$(CURDIR)/}; \
			mkdir -p "$${to%/*}" && mv "$$f" "$$to" && inputs="$$inputs $$to"; \
		done; \
	done;

fuzz-go:
	@trap 'exit 130' INT; failed=; inputs=; \
	$(if $(PKG)$(CLOSED_PKG),,$(call fuzz_module,engine,./...)) \
	$(if $(PKG)$(CLOSED_PKG),,$(if $(ENGINE_CLOSED),$(call fuzz_module,Closed/engine,./...))) \
	$(if $(PKG),$(call fuzz_module,engine,$(PKG))) \
	$(if $(CLOSED_PKG),$(call fuzz_module,Closed/engine,$(CLOSED_PKG))) \
	for f in $$inputs; do echo "failing input $$f:"; cat "$$f"; done; \
	if [ -n "$$failed" ]; then printf 'fuzz failed: %s\n' $$failed; exit 1; fi

# test-race runs the engine's tests under Go's race detector and the Swift packages' under
# Thread Sanitizer.
test-race: test-race-go test-race-swift

# test-race-go is the engine's half alone; PKG and CLOSED_PKG pick packages, RUN picks tests. The
# race detector slows a test several times, and a shared runner more: a package has longer than go
# test's own ten minutes, a wait for a state longer than its one-minute guard, and both modules run
# whatever the first says.
RACE_TIMEOUT := 60m
RACE_WAIT := 10m
test-race-go:
ifneq ($(PKG)$(CLOSED_PKG),)
	$(if $(PKG),cd engine && go test -race $(PKG) $(if $(RUN),-run '$(RUN)'))
	$(if $(CLOSED_PKG),cd Closed/engine && $(call go-check,$(CLOSED_PKG)) && go test -race $(CLOSED_PKG) $(if $(RUN),-run '$(RUN)'))
else
	@status=0; (cd engine && OUTWRIGHT_TEST_WAIT=$(RACE_WAIT) go test -race -timeout $(RACE_TIMEOUT) ./...) || status=1; \
	$(if $(ENGINE_CLOSED),(cd Closed/engine && OUTWRIGHT_TEST_WAIT=$(RACE_WAIT) go test -race -timeout $(RACE_TIMEOUT) ./...) || status=1;) exit $$status
endif

ifneq ($(PKG)$(CLOSED_PKG),)
# PKG (in engine/) and CLOSED_PKG (in Closed/engine/), with RUN to pick tests: only those, for
# focused runs during development (make test-go PKG=./client/mcp RUN=Redial); V=1 prints what
# the tests log as they pass; COUNT=n runs them n times over, to shake out a race; BENCH runs those benchmarks too, with their allocations
# (RUN='^$$' BENCH=. for benchmarks alone). gofmt and go vet (with the fuzz tag) check those
# packages first, so a fix that only ever gets a focused run is formatted and vetted too.
go-check = test -z "$$(gofmt -l $(patsubst %/...,%,$(1)))" || (gofmt -l $(patsubst %/...,%,$(1)); echo "gofmt needed"; exit 1) && go vet -tags fuzz $(1)
test-go:
	$(if $(PKG),cd engine && $(call go-check,$(PKG)) && go test $(if $(V),-v) $(if $(COUNT),-count=$(COUNT)) $(PKG) $(if $(RUN),-run '$(RUN)') $(if $(BENCH),-bench '$(BENCH)' -benchmem))
	$(if $(CLOSED_PKG),cd Closed/engine && go test $(if $(V),-v) $(if $(COUNT),-count=$(COUNT)) $(CLOSED_PKG) $(if $(RUN),-run '$(RUN)') $(if $(BENCH),-bench '$(BENCH)' -benchmem))
else
test-go: engine-cross
	@test -z "$$(gofmt -l engine $(if $(ENGINE_CLOSED),Closed/engine))" || (gofmt -l engine Closed/engine; echo "gofmt needed"; exit 1)
	cd engine && go vet -tags fuzz ./...
	$(if $(ENGINE_CLOSED),cd Closed/engine && go vet -tags fuzz ./...)
	@mkdir -p .build/test-results && rm -f .build/test-results/go-*.status
	@$(if $(ENGINE_CLOSED),(cd Closed/engine && go test ./... >../../.build/test-results/go-closed.log 2>&1; echo $$? >../../.build/test-results/go-closed.status) & closed=$$!;) \
		(cd engine && go test ./... >../.build/test-results/go-engine.log 2>&1; echo $$? >../.build/test-results/go-engine.status); \
		$(if $(ENGINE_CLOSED),wait $$closed;) status=0; \
		for m in engine $(if $(ENGINE_CLOSED),closed); do \
			cat .build/test-results/go-$$m.log; \
			[ "$$(cat .build/test-results/go-$$m.status)" = 0 ] || { echo "test-go: $$m FAILED, the output is in .build/test-results/go-$$m.log"; status=1; }; \
		done; exit $$status
	$(if $(ENGINE_CLOSED),cd Closed/engine && go vet -tags e2e ./e2e/...)
endif

# Both timing targets run with -count=1: a cached pass is an old figure, not a measurement.
#
# test-perf times every read command and the owner's changes, cold and warm, on the ready-made
# mailbox at 250,000 messages and at 2,500, and fails one more than three times slower on the large
# one (a search of the mail: one over 60 ms on it), or a change more than three times slower while
# a sync writes new mail, whatever the
# machine's load (engine/compose/perf_test.go). Both are ready-made and
# kept outside every checkout, ~/.local/share/outwright-perf/mailbox.db and mailbox-2500.db, the
# small one cut from the large: a run copies them, migrated forward on a new schema, and never makes
# or changes them. Each part runs whether the one before it failed or not.
# The services' own slow paths are held to the same rule in their packages (PERF_SERVICES): saving
# an event at 20,000 events, a contacts run at 50,000 contacts, keeping fetched bodies at 50,000
# and opening a message while signed mail syncs.
# PERF_STORE=<path> times every read and change on a copy of that store instead, and judges nothing;
# RUN=<test> runs the tests matching it alone (TestWritesDoNotGrowWithTheMailbox, the changes).
PERF_SERVICES := ./services/davsync/ ./services/contacts/ ./services/mail/
PERF_SERVICE_TESTS := DoesNotGrow|IsNotSlowed
test-perf:
	cd engine && $(if $(PERF_STORE),PERF_STORE='$(abspath $(PERF_STORE))' go test -count=1 -tags perf -v -timeout 180m -run TestReadsOnAStore ./compose/,\
		{ status=0; \
		go test -count=1 -tags perf -v -timeout 180m -run '$(or $(RUN),TestReadsDoNotGrowWithTheMailbox|TestWritesDoNotGrowWithTheMailbox)' ./compose/ || status=1; \
		go test -count=1 -tags perf -v -timeout 30m -run '$(or $(RUN),$(PERF_SERVICE_TESTS))' $(PERF_SERVICES) || status=1; \
		exit $$status; })

# test-snappy times each action the screens send (the list, the folders, the accounts, a thread, a
# message, the calendar, the contacts, the settings, the Notifications switch, a rename, a flag)
# on a generated mailbox of 2,500 messages with every mail server, the relay and the engine's own
# work held, and fails one that takes over 25 ms to answer (engine/compose/snappy_test.go).
test-snappy:
	cd engine && go test -count=1 -tags perf -v -timeout 10m -run TestTheUsersActionsAnswerWithin25ms ./compose/

# contract-update rewrites the catalog's golden files (the contract, and the closed build's MCP
# schemas) from the commands as they are now; run it after a change to the catalog, and read the diff.
contract-update:
	cd engine && go test ./compose -run Contract -update-contract
	cd engine && go test ./client/mcp -run TestSchemasMatchGolden -update
	$(if $(ENGINE_CLOSED),cd Closed/engine && go test ./full -run 'Contract|Schema' -update-contract -update)
endif

# The open module builds for Linux and Windows too, every package with its tests (vet type-checks
# them, which a cross-built test binary cannot run here): there the Mac's own package is empty and
# the daemon says it is not yet supported.
engine-cross:
	cd engine && GOOS=linux CGO_ENABLED=0 go vet -tags fuzz ./...
	cd engine && GOOS=windows CGO_ENABLED=0 go vet -tags fuzz ./...

# The engine as the phone will link it (engine/mobile/check), bound for iOS with gomobile, so no
# package the phone links gains something it can't build. gomobile is installed at the version
# engine/go.mod pins.
GOBIN := $(shell go env GOPATH)/bin
engine-ios:
	@test -x "$(GOBIN)/gomobile" -a -x "$(GOBIN)/gobind" || (cd engine && go install golang.org/x/mobile/cmd/gomobile golang.org/x/mobile/cmd/gobind)
	rm -rf .build/engine-ios && mkdir -p .build/engine-ios
	cd engine && PATH="$(GOBIN):$$PATH" $(CURDIR)/EngineBind/bind.sh -target=ios -o $(CURDIR)/.build/engine-ios/Check.xcframework ./mobile/check

# The engine the open app links (engine/mobile/app): lifecycle and bytes only, as Engine.xcframework.
# Bound from engine/ where it is here, else from the published engine
# (github.com/outwright/outwright-engine) at the version EngineBind/go.mod pins, which Go fetches.
ENGINE_BIND := $(if $(ENGINE),engine,EngineBind)
ENGINE_APP := $(if $(ENGINE),./mobile/app,github.com/outwright/outwright-engine/mobile/app)
engine-mobile:
	@test -x "$(GOBIN)/gomobile" -a -x "$(GOBIN)/gobind" || (cd $(ENGINE_BIND) && go install golang.org/x/mobile/cmd/gomobile golang.org/x/mobile/cmd/gobind)
	rm -rf .build/engine-mobile && mkdir -p .build/engine-mobile
	cd $(ENGINE_BIND) && PATH="$(GOBIN):$$PATH" $(CURDIR)/EngineBind/bind.sh -target=ios,iossimulator -o $(CURDIR)/.build/engine-mobile/Engine.xcframework $(ENGINE_APP)

# The build's one version: the apps show it (in their Info.plist as OutwrightVersion; every
# xcodebuild a make runs takes it from the environment), the phone's engine answers with it, and the
# daemon, the CLI and the MCP server are stamped with it (--version, the about command). VERSION
# when it is set (a release sets it); version.txt's X.Y.Z on a commit tagged as that release with
# nothing changed; else version.txt's X.Y.Z and this commit (-dirty with changes), dev- and the
# commit without a version.txt, -local outside a git checkout.
ifndef OUTWRIGHT_VERSION
VERSION_TXT := $(shell tr -d '[:space:]' < version.txt 2>/dev/null)
VERSION_COMMIT := $(or $(shell git describe --always --dirty --exclude '*' 2>/dev/null),local)
VERSION_TAGGED := $(if $(VERSION_TXT),$(shell git describe --exact-match --dirty --match 'outwright-v$(VERSION_TXT)' --match 'v$(VERSION_TXT)' 2>/dev/null))
OUTWRIGHT_VERSION := $(or $(VERSION),$(if $(filter outwright-v$(VERSION_TXT) v$(VERSION_TXT),$(VERSION_TAGGED)),$(VERSION_TXT),$(or $(VERSION_TXT),dev)-$(VERSION_COMMIT)))
endif
export OUTWRIGHT_VERSION
VERSION_LDFLAGS = -X github.com/outwright/outwright-engine/compose.Version=$(OUTWRIGHT_VERSION) \
	-X github.com/outwright/outwright-engine/client/cli.Version=$(OUTWRIGHT_VERSION)

# The daemon and the CLI into .build/engine/: the full build's where Closed/engine exists, else
# the open build's. DAEMON_LDFLAGS carries a build's values (none in the open build); both are
# stamped with OUTWRIGHT_VERSION, which the built binaries are checked to answer.
daemon:
	mkdir -p .build/engine
	cd $(if $(ENGINE_CLOSED),Closed/engine,engine) && go build -ldflags '$(DAEMON_LDFLAGS) $(VERSION_LDFLAGS)' -o $(CURDIR)/.build/engine/ ./cmd/outwrightd ./cmd/outwright
	@for bin in outwrightd outwright; do \
		test "$$(.build/engine/$$bin --version)" = "$$bin $(OUTWRIGHT_VERSION)" || { echo "$$bin is not stamped $(OUTWRIGHT_VERSION)"; exit 1; }; \
	done

# The open daemon and CLI into .build/engine-open/, for this Mac only (a development build; a release
# is universal), stamped with OUTWRIGHT_VERSION: from engine/ where it is here, else the published
# engine at the version EngineBind/go.mod pins. OUTWRIGHT_TEAM is the Apple team you sign the Mac app
# with (its DEVELOPMENT_TEAM): the daemon then verifies that team's Outwright app as the owner's, so
# its sends are not asked about in a system alert. Verified is an app signed by that team as a release
# is (hardened runtime, no get-task-allow) whose bundle id starts app.outwright. (OUTWRIGHT_BUNDLE_ID).
# Empty (the default), it verifies no app.
ENGINE_CMD := $(if $(ENGINE),./cmd,github.com/outwright/outwright-engine/cmd)
OUTWRIGHT_TEAM ?=
TEAM_LDFLAGS = $(if $(OUTWRIGHT_TEAM),-X main.team=$(OUTWRIGHT_TEAM))
daemon-open:
	mkdir -p .build/engine-open
	cd $(ENGINE_BIND) && go build -ldflags '$(VERSION_LDFLAGS) $(TEAM_LDFLAGS)' -o $(CURDIR)/.build/engine-open/ \
		$(ENGINE_CMD)/outwrightd $(ENGINE_CMD)/outwright

# The helpers into a built Mac app's Contents/Helpers, as every build of it carries them: the CLI,
# and the daemon in a bundle of its own (the notification centre serves only a bundle, and a
# keychain access group needs a provisioning profile, which only a bundle holds), started through
# the link Contents/Helpers/outwrightd. Each is signed ad hoc; a release signs them again.
#   make mac-helpers APP=<Outwright.app> DAEMON=<outwrightd> CLI=<outwright>
# DAEMON_BUNDLE_ID is the daemon bundle's identifier, VERSION its version (default the app's).
DAEMON_BUNDLE := Outwright Daemon.app
DAEMON_BUNDLE_ID ?= org.example.outwright.daemon
MAC_HELPERS = $(APP)/Contents/Helpers
MAC_DAEMON = $(MAC_HELPERS)/$(DAEMON_BUNDLE)/Contents
mac-helpers:
	@test -n "$(APP)" -a -f "$(APP)/Contents/Info.plist" -a -x "$(DAEMON)" -a -x "$(CLI)" || \
		{ echo "mac-helpers: APP (a built app), DAEMON and CLI are needed"; exit 1; }
	rm -rf "$(MAC_HELPERS)"
	mkdir -p "$(MAC_DAEMON)/MacOS" "$(MAC_DAEMON)/Resources"
	cp "$(DAEMON)" "$(MAC_DAEMON)/MacOS/outwrightd"
	cp "$(CLI)" "$(MAC_HELPERS)/outwright"
	@set -e; plist="$(MAC_DAEMON)/Info.plist"; \
	version="$(or $(VERSION),$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' '$(APP)/Contents/Info.plist'))"; \
	plutil -create xml1 "$$plist"; \
	plutil -insert CFBundleIdentifier -string "$(DAEMON_BUNDLE_ID)" "$$plist"; \
	plutil -insert CFBundleName -string Outwright "$$plist"; \
	plutil -insert CFBundleDisplayName -string Outwright "$$plist"; \
	plutil -insert CFBundleExecutable -string outwrightd "$$plist"; \
	plutil -insert CFBundlePackageType -string APPL "$$plist"; \
	plutil -insert CFBundleInfoDictionaryVersion -string 6.0 "$$plist"; \
	plutil -insert CFBundleShortVersionString -string "$$version" "$$plist"; \
	plutil -insert CFBundleVersion -string "$$version" "$$plist"; \
	plutil -insert LSMinimumSystemVersion -string 26.0 "$$plist"; \
	plutil -insert LSUIElement -bool YES "$$plist"; \
	if [ -f "$(APP)/Contents/Resources/AppIcon.icns" ]; then \
		cp "$(APP)/Contents/Resources/AppIcon.icns" "$(MAC_DAEMON)/Resources/"; \
		plutil -insert CFBundleIconFile -string AppIcon "$$plist"; \
	fi; \
	printf 'APPL????' >"$(MAC_DAEMON)/PkgInfo"
	ln -s "$(DAEMON_BUNDLE)/Contents/MacOS/outwrightd" "$(MAC_HELPERS)/outwrightd"
	codesign --force --sign - --identifier outwright "$(MAC_HELPERS)/outwright"
	codesign --force --sign - "$(MAC_HELPERS)/$(DAEMON_BUNDLE)"
	@echo "[mac-helpers] $(MAC_HELPERS)"

-include private.mk

# A run of tests keeps the Mac awake for as long as make runs, and no longer: one caffeinate (no
# idle sleep, no system sleep on power) that ends with this make process. scripts/e2e.sh keeps its own `caffeinate -dims` (display too) for its run.
AWAKE_GOALS := test test-go test-swift test-optimized test-race test-race-go test-race-swift \
	test-perf fuzz fuzz-go fuzz-swift push-script-test e2e%
ifneq ($(filter $(AWAKE_GOALS),$(MAKECMDGOALS)),)
$(shell command -v caffeinate >/dev/null && { caffeinate -is -w $$PPID >/dev/null 2>&1 & })
endif
