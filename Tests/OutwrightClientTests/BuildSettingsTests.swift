// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightClient

@Suite struct BuildSettingsTests {
    @Test func emptyValuesMeanMissing() {
        let settings = BuildSettings(info: [
            "OutwrightRelay": "", "OutwrightAppGroup": "$(OUTWRIGHT_APP_GROUP)", "OutwrightOther": "  ",
        ])
        #expect(settings.relay == nil)
        #expect(settings.appGroup == nil)
        #expect(settings.value("OutwrightOther") == nil)
    }

    @Test func relayMustBeHTTPS() {
        #expect(BuildSettings(info: ["OutwrightRelay": "http://relay.example.org/v1"]).relay == nil)
        #expect(BuildSettings(info: ["OutwrightRelay": "not a url"]).relay == nil)
    }

    @Test func readsEveryValue() {
        let settings = BuildSettings(info: [
            "OutwrightRelay": "https://relay.example.org/v1", "OutwrightAppGroup": "group.org.example.outwright",
            "OutwrightAPNsEnvironment": "development", "OutwrightOther": "x", "NotOurs": "y",
        ])
        #expect(settings.relay == URL(string: "https://relay.example.org/v1"))
        #expect(settings.appGroup == "group.org.example.outwright")
        #expect(settings.value("OutwrightOther") == "x")
        #expect(settings.value("NotOurs") == nil)
    }

    @Test func nonStringValuesAreIgnored() {
        let settings = BuildSettings(info: ["OutwrightRelay": 42, "OutwrightAppGroup": ["x"]])
        #expect(settings.relay == nil)
        #expect(settings.appGroup == nil)
    }

    /// The App Attest key's keychain service is the build's: the full build keeps the one the key
    /// has always been under, so a device the relay knows keeps its key; a build that sets none
    /// gets a service of the app's own, never one of the maintainer's.
    @Test func theAttestKeysServiceIsTheBuildsOwn() {
        let full = BuildSettings(info: ["OutwrightAttestService": "com.example.kept"])
        #expect(full.attestService == "com.example.kept")
        let open = BuildSettings(info: ["OutwrightAttestService": "$(OUTWRIGHT_ATTEST_SERVICE)"])
        #expect(open.attestService == BuildSettings(info: [:]).attestService)
        #expect(open.attestService != full.attestService && !open.attestService.isEmpty)
    }

    @Test func launchHooksAreAListOfNames() {
        #expect(BuildSettings(info: [:]).launchHooks.isEmpty)
        #expect(BuildSettings(info: ["OutwrightLaunchHooks": "$(OUTWRIGHT_LAUNCH_HOOKS)"]).launchHooks.isEmpty)
        #expect(BuildSettings(info: ["OutwrightLaunchHooks": "A, B ,,C"]).launchHooks == ["A", "B", "C"])
    }
}
