// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import OutwrightUI
import Testing

@testable import OutwrightPhone

/// Where the phone can push, the relay's wake and the app group's container.
@Suite struct PhonePushTests {
    @Test @MainActor func pushNeedsARelayAndAnAppGroup() {
        let relay = URL(string: "https://relay.example.org/v1")
        let container = URL(fileURLWithPath: "/tmp/group")
        #expect(PhonePush.support(relay: relay, container: container, ask: { true }, register: {}) != nil)
        #expect(PhonePush.support(relay: nil, container: container, ask: { true }, register: {}) == nil)
        #expect(PhonePush.support(relay: relay, container: nil, ask: { true }, register: {}) == nil)
    }

    @Test func theRelaysWakeNamesASubscription() {
        #expect(PhonePush.isWake(["w": "sub-1"]))
        #expect(!PhonePush.isWake([:]))
        #expect(!PhonePush.isWake(["w": ""]))
        #expect(!PhonePush.isWake(["w": 42]))
        #expect(!PhonePush.isWake(["w": String(repeating: "x", count: 129)]))
        #expect(PhonePush.isWake(["w": String(repeating: "x", count: 128)]))
    }

    @Test func noAppGroupHasNoContainer() {
        var asked: [String] = []
        #expect(PushPlaces.container(appGroup: nil) { asked.append($0); return URL(fileURLWithPath: "/x") } == nil)
        #expect(asked.isEmpty)
        let found = PushPlaces.container(appGroup: "group.example") { _ in URL(fileURLWithPath: "/shared") }
        #expect(found == URL(fileURLWithPath: "/shared"))
    }
}
