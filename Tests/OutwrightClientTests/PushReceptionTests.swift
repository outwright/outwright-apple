// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Synchronization
import Testing
import UserNotifications

@testable import OutwrightClient

/// What the notification extension handed iOS.
final class Handed: @unchecked Sendable {
    private let lock = NSLock()
    private var contents: [UNNotificationContent] = []

    func hand(_ content: UNNotificationContent) { lock.withLock { contents.append(content) } }
    var all: [UNNotificationContent] { lock.withLock { contents } }

    /// Waits for a first content.
    func first(fileID: String = #fileID, line: Int = #line) async throws -> UNNotificationContent? {
        try await waitUntilAsync("a content handed iOS", fileID: fileID, line: line) { !self.all.isEmpty }
        return all.first
    }
}

/// A push as it came: a subscription id and the generic words.
func push(_ info: [AnyHashable: Any] = ["s": "sub-1"]) -> UNNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = "Outwright"
    content.body = "New mail"
    content.userInfo = info
    content.sound = .default
    return content
}

private let receptionWords = PushWords(protectedBody: "Encrypted") { "\($0) new messages" }

@Suite struct PushReceptionTests {
    func reception(
        quiet: Bool = false, container: Bool = true, deadline: Duration = .seconds(5),
        open: @escaping @Sendable () async -> EngineOpening = { .failed }
    ) -> PushReception {
        PushReception(
            words: receptionWords, budget: .milliseconds(100), deadline: deadline, quietNow: { quiet },
            hasContainer: { _ in container }, open: { _ in await open() })
    }

    @Test func aPushWithoutASubscriptionGoesOutAsItCame() {
        let handed = Handed()
        let original = push([:])
        reception().receive(original, appGroup: "group.example", deliver: handed.hand)
        #expect(handed.all.count == 1)
        #expect(handed.all.first === original)
    }

    @Test func aSubscriptionIdIsShortAndNotEmpty() {
        #expect(PushReception.subscription(["s": "sub-1"]) == "sub-1")
        #expect(PushReception.subscription(["s": ""]) == nil)
        #expect(PushReception.subscription(["s": 7]) == nil)
        #expect(PushReception.subscription(["s": String(repeating: "x", count: 129)]) == nil)
    }

    @Test func withoutTheAppGroupThePushGoesOutAsItCame() {
        let handed = Handed()
        reception(container: false).receive(push(), appGroup: "group.example", deliver: handed.hand)
        #expect(handed.all.count == 1)
        reception().receive(push(), appGroup: nil, deliver: handed.hand)
        #expect(handed.all.count == 2)
    }

    /// Waits until everything the push set going has ended, so nothing more can be handed over.
    private func settled(_ reception: PushReception, fileID: String = #fileID, line: Int = #line) async throws {
        _ = try await finished(Task { await reception.settled() }, "the push settled", fileID: fileID, line: line)
    }

    /// Its deadline's timer, which also delivers, comes after a moment: the work comes first.
    @Test func anEngineThatDoesNotOpenLeavesTheGenericNotification() async throws {
        let handed = Handed()
        let reception = reception(deadline: .milliseconds(300))
        reception.receive(push(), appGroup: "group.example", deliver: handed.hand)
        let content = try await handed.first()
        #expect(content?.body == "New mail")
        #expect(content?.sound != nil)
        try await settled(reception)
        #expect(handed.all.count == 1)
    }

    /// The home stays held past the deadline: what goes out is the push as it came, once, by the
    /// deadline (the test waits for its timer, which must come).
    @Test func aHeldHomeStillDeliversByTheDeadlineOnce() async throws {
        let handed = Handed()
        let reception = reception(deadline: .milliseconds(300)) { .held }
        reception.receive(push(), appGroup: "group.example", deliver: handed.hand)
        try await settled(reception)
        #expect(handed.all.count == 1)
        #expect(handed.all.first?.body == "New mail")
    }

    @Test func iOSsWarningDeliversOnce() async throws {
        let handed = Handed()
        let reception = reception(deadline: .milliseconds(300)) { .held }
        reception.receive(push(), appGroup: "group.example", deliver: handed.hand)
        reception.timeWillExpire()
        _ = try await handed.first()
        reception.timeWillExpire()
        try await settled(reception)
        #expect(handed.all.count == 1)
    }

    @Test func underDoNotDisturbThePushComesQuietly() async throws {
        let handed = Handed()
        reception(quiet: true).receive(push(), appGroup: "group.example", deliver: handed.hand)
        let content = try await handed.first()
        #expect(content?.interruptionLevel == .passive)
        #expect(content?.sound == nil)
    }
}

@Suite struct PushDeliveryTests {
    @Test func theShowingsWordsReplaceTheGenericOnes() {
        let handed = Handed()
        let delivery = PushDelivery(handed.hand, original: push(), quietNow: { false })
        let showing = PushShowing(
            text: PushNoticeText(title: "Bo", body: "Lunch?"), thread: "a1", userInfo: ["account": "a1"], badge: 3,
            why: "", quiet: false)
        #expect(delivery.claim(showing))
        delivery.hand()
        let content = handed.all.first
        #expect(content?.title == "Bo")
        #expect(content?.body == "Lunch?")
        #expect(content?.threadIdentifier == "a1")
        #expect(content?.badge == 3)
        #expect(content?.userInfo["account"] as? String == "a1")
        #expect(content?.userInfo["s"] as? String == "sub-1")
    }

    @Test func nothingToTellComesQuietly() {
        let handed = Handed()
        let delivery = PushDelivery(handed.hand, original: push(), quietNow: { false })
        _ = delivery.claim(PushShowing(text: nil, thread: nil, userInfo: [:], badge: nil, why: "", quiet: true))
        delivery.hand()
        #expect(handed.all.first?.interruptionLevel == .passive)
        #expect(handed.all.first?.sound == nil)
    }

    @Test func onlyTheFirstClaimDelivers() {
        let handed = Handed()
        let delivery = PushDelivery(handed.hand, original: push(), quietNow: { false })
        #expect(delivery.claim(nil))
        #expect(!delivery.claim(nil))
        delivery.hand()
        delivery.hand()
        #expect(handed.all.count == 1)
    }
}
