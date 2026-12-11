// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

private let support = URL(fileURLWithPath: "/Users/owner/Library/Application Support")
private let helpers = URL(fileURLWithPath: "/Applications/Outwright.app/Contents/Helpers")
private let helper = helpers.appending(path: "outwrightd")
private let built = "/work/outwright/.build/agent/Helpers/outwrightd"

@Suite struct DaemonLaunchTests {
    @Test func theHomeIsTheDaemonsOwn() {
        #expect(DaemonLaunch.home(environment: [:], applicationSupport: support, overrides: true).path
            == "/Users/owner/Library/Application Support/Outwright")
        // As the daemon and the command line take it: OUTWRIGHT_HOME, when set, is the home.
        #expect(DaemonLaunch.home(environment: ["OUTWRIGHT_HOME": "/tmp/ow"], applicationSupport: support, overrides: true).path
            == "/tmp/ow")
        #expect(DaemonLaunch.home(environment: ["OUTWRIGHT_HOME": ""], applicationSupport: support, overrides: true).path
            == "/Users/owner/Library/Application Support/Outwright")
    }

    @Test func theBundledHelperIsStarted() throws {
        let launch = try #require(DaemonLaunch.make(
            home: URL(fileURLWithPath: "/tmp/ow"), helpers: helpers,
            environment: ["OUTWRIGHT_DAEMON": built, "PATH": "/usr/bin"], overrides: true, runnable: { _ in true }))
        #expect(launch.executable.path == helper.path)
        // The daemon is told its home as the command line tells it, and keeps the rest of the environment.
        #expect(launch.environment["OUTWRIGHT_HOME"] == "/tmp/ow")
        #expect(launch.environment["PATH"] == "/usr/bin")
    }

    @Test func aDevelopmentRunStartsTheDaemonItIsGiven() throws {
        let launch = try #require(DaemonLaunch.make(
            home: URL(fileURLWithPath: "/tmp/ow"), helpers: helpers,
            environment: ["OUTWRIGHT_DAEMON": built], overrides: true, runnable: { $0.path == built }))
        #expect(launch.executable.path == built)
        let noBundle = try #require(DaemonLaunch.make(
            home: URL(fileURLWithPath: "/tmp/ow"), helpers: nil,
            environment: ["OUTWRIGHT_DAEMON": built], overrides: true, runnable: { _ in true }))
        #expect(noBundle.executable.path == built)
    }

    @Test func noDaemonToStartIsNone() {
        #expect(DaemonLaunch.make(
            home: URL(fileURLWithPath: "/tmp/ow"), helpers: helpers, environment: [:], overrides: true, runnable: { _ in false }) == nil)
        #expect(DaemonLaunch.make(
            home: URL(fileURLWithPath: "/tmp/ow"), helpers: helpers,
            environment: ["OUTWRIGHT_DAEMON": built], overrides: true, runnable: { _ in false }) == nil)
        #expect(DaemonLaunch.make(
            home: URL(fileURLWithPath: "/tmp/ow"), helpers: nil,
            environment: ["OUTWRIGHT_DAEMON": ""], overrides: true, runnable: { _ in true }) == nil)
    }

    @Test func aShippedBuildTakesNoOverrideFromItsEnvironment() throws {
        let environment = ["OUTWRIGHT_HOME": "/tmp/ow", "OUTWRIGHT_DAEMON": built]
        #expect(DaemonLaunch.home(environment: environment, applicationSupport: support, overrides: false).path
            == "/Users/owner/Library/Application Support/Outwright")
        let launch = try #require(DaemonLaunch.make(
            home: URL(fileURLWithPath: "/tmp/ow"), helpers: helpers, environment: environment, overrides: false,
            runnable: { _ in true }))
        #expect(launch.executable.path == helper.path)
        // Without the bundle's helper there is nothing to start: the environment names none.
        #expect(DaemonLaunch.make(
            home: URL(fileURLWithPath: "/tmp/ow"), helpers: helpers, environment: environment, overrides: false,
            runnable: { $0.path == built }) == nil)
    }

    @Test func overridesAreOnlyWhereTheBuildSaysYes() {
        #expect(DaemonLaunch.overrides(build: "YES"))
        #expect(!DaemonLaunch.overrides(build: "NO"))
        #expect(!DaemonLaunch.overrides(build: nil))
        #expect(!DaemonLaunch.overrides(build: ""))
    }
}
