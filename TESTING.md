# Testing

## What is here

- **Unit tests** in `Tests/`, one target per module, run with `make test-swift` (part of `make test`) in Debug,
  and with `make test-optimized` built optimized as the App Store build is, since some compiler
  faults show only there (slow; the maintainer's CI runs it on every push, in `make ci`).
- **A scripted engine** in `Sources/OutwrightClientFakes`: the app's tests talk to it over the
  engine's protocol, as the app talks to the engine, with synthetic mail on `example.org`
  addresses, and a fake HTTP server on loopback for what the app fetches itself. None of these
  tests touches a real mailbox.
- **Lint:** SwiftLint, strict, enforces the project's rules,
  including no traps and no web view outside the reading pane.

**A test is a scenario, not one check.** A test sets up once (a fake server, a store, a model) and runs a whole series of steps and checks against it, the way a user's session goes, instead of repeating the setup for each assertion. A new behaviour or a fault's regression check is added as steps to the scenario that already reaches that state; a new test is written only when no scenario reaches it. Tests use the smallest data that shows the behaviour: speed at scale is measured, never proven by a unit test building a large data set.

**No clock decides a test.** A test takes its order from gates (a held channel, a fake's hold and release) or from waiting on the state itself, so it passes on a loaded machine exactly as on an idle one. The wait helpers, Go's `engine/fakes/wait` and Swift's `Sources/OutwrightClientFakes/Waiting.swift` (`waitUntil`), hold the only clock a test may touch: a one-minute hang guard that fails the test when it runs out. No sleep makes something happen, no short deadline decides an outcome, and an absence is proven by a barrier the system must pass after it. `make lint` (`.swiftlint-tests.yml`) and the engine's arch test refuse a sleep, a timer or a short timeout in test code outside the helpers. To prove a test still fails on its fault, break the behaviour and run it with `OUTWRIGHT_TEST_WAIT=5s`, which shortens the helpers' limit; nothing else sets it. A timer in product code (a timeout, a deadline, a poll or retry interval) is reached through a seam whose nil is the real clock, and the test fires it by hand; a test never gives the product a short duration and waits for it to pass.

`make test` runs every unit test and lint and builds nothing a test does not need; run it before you open a pull
request. Its last line says how long it took. A Swift test target whose code passed before is reported from the result records in `.build/test-results/` instead of run again, and Go's test cache does the same for a package. `make test ALL=YES` runs everything again, and `make coverage` does so with line coverage on and lists it per Go package and per Swift module, weakest first (`.build/coverage/`). `make build` builds the apps, and `make ci` runs both and `make test-optimized`. On Linux, `make test` runs the engine's tests and leaves out the Swift half, which needs a Mac; the tests that start the daemon are skipped there, since it runs on macOS only so far.

## Fuzz tests

Readers of outside data are fed arbitrary bytes and must never crash or panic. The fuzz tests are no unit tests and `make test` leaves them out: `make fuzz` runs them, the Go ones fuzzed for `FUZZTIME` each (default 10s) and the Swift suites named `FuzzTests`. A change to an interface runs that interface's fuzz tests (`make fuzz-go PKG=… RUN=…`, `make fuzz-swift FILTER=…`).

## The engine

The engine in Go (`engine/`: what the app links, and the daemon `outwrightd` with the
`outwright` command and MCP server) has tests of its own, which `make test-go` runs
(part of `make test`):

- **Unit tests** beside each package, with `go test`.
- **Fake servers** in `engine/fakes`: IMAP, SMTP, CalDAV and CardDAV, Graph and OAuth, in process
  on loopback, with synthetic mail on `example.org` addresses.
- **The user's actions held to 25 ms in the engine:** `make test-snappy` runs every action the screens send (lists, a message, the settings, the Notifications switch, a rename, a flag) against the real engine on a generated mailbox of 2,500 messages while every mail server, the relay and the engine's own background work are held, and fails one that takes over 25 ms to answer, so the screens keep the rest of the 200 ms the owner may wait. It runs on its own, in neither `make ci` nor `make test`; the unit test beside it (`TestTheUsersActionsAnswerWhileTheWorldIsHeld`) holds the same world and requires each action to answer, also across a suspension a return races.
- **The layering:** `engine/arch_test.go` fails on a package that imports one it may not.
- **The MCP server:** a golden file over every tool's schema, and the MCP specification's cases.
- **The clients end to end:** the CLI and the MCP server against a daemon run on the fakes.
- **gofmt** and **go vet**, here and for every portable package on Linux and Windows. The
  packages the phone links are bound for iOS with gomobile by `make build`.

## What runs on a pull request

Nothing runs on GitHub. When the maintainer brings a pull request home, it runs `make test`
and the integration tests below before it lands.

## What the maintainer runs

Beyond these, the maintainer keeps integration tests that drive the app in the iOS simulator
against real IMAP, SMTP, CalDAV, CardDAV and JMAP servers (Stalwart and Dovecot) in local
containers, and the daemon the same way, through its command and its MCP server. They are not published. Every change, and every pull request before it lands,
passes them. When one fails on your pull request, the maintainer tells you what failed and how
to reproduce it with the fakes, or fixes it on the way in.
