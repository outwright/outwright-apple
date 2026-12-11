// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightUI
import Testing
import UserNotifications

@testable import OutwrightPhone

/// What a tapped notification opens, on the model in front or once there is one.
@MainActor
@Suite struct NotificationTapsTests {
    /// A model in front, recording what it was asked to show.
    final class Front: TapOpening {
        var events: [EventRequest] = []
        var messages: [MessageRequest] = []
        var order: [String] = []

        func showEvent(_ request: EventRequest) {
            events.append(request)
            order.append("event")
        }

        func showMessage(_ request: MessageRequest) {
            messages.append(request)
            order.append("message")
        }
    }

    @Test func aNewMailNoticeOpensItsMessage() {
        let tap = NotificationTaps.tapped(
            identifier: NoticePlan.identifierPrefix + "a1.1", userInfo: ["account": "a1", "message": "m42"])
        guard case .message(let request)? = tap else {
            Issue.record("no message request")
            return
        }
        #expect(request.message == "m42")
        #expect(request.account == "a1")
    }

    @Test func aPushOpensItsAccountsInbox() {
        let tap = NotificationTaps.tapped(identifier: "push", userInfo: ["s": "sub", "account": "a1"])
        guard case .message(let request)? = tap else {
            Issue.record("no message request")
            return
        }
        #expect(request.account == "a1")
        #expect(request.message == nil)
    }

    @Test func aReminderOpensItsEvent() {
        let tap = NotificationTaps.tapped(
            identifier: EventRequest.reminderPrefix + "e1", userInfo: ["event": "e1", "occurrence": "o2"])
        guard case .event(let request)? = tap else {
            Issue.record("no event request")
            return
        }
        #expect(request.event == "e1")
        #expect(request.occurrence == "o2")
    }

    @Test func anotherNotificationOpensNothing() {
        #expect(NotificationTaps.tapped(identifier: "other", userInfo: ["event": "e1"]) == nil)
        #expect(NotificationTaps.tapped(identifier: EventRequest.reminderPrefix + "e1", userInfo: [:]) == nil)
    }

    @Test func aTapOpensOnTheModelInFront() {
        let taps = NotificationTaps()
        let front = Front()
        taps.front = front
        taps.open(.event(EventRequest(event: "e1", occurrence: nil)))
        taps.open(.message(MessageRequest(message: "m1", account: "a1")))
        #expect(front.events.map(\.event) == ["e1"])
        #expect(front.messages.map(\.message) == ["m1"])
    }

    @Test func aTapBeforeTheModelOpensOnceItIsThere() {
        let taps = NotificationTaps()
        taps.open(.event(EventRequest(event: "e1", occurrence: nil)))
        taps.open(.message(MessageRequest(message: "m1", account: "a1")))
        let front = Front()
        taps.front = front
        #expect(front.order.isEmpty)
        taps.openPending()
        #expect(front.order == ["message", "event"])
        taps.openPending()
        #expect(front.order == ["message", "event"])
    }

    @Test func onlyTheLatestTapWaits() {
        let taps = NotificationTaps()
        taps.open(.event(EventRequest(event: "e1", occurrence: nil)))
        taps.open(.event(EventRequest(event: "e2", occurrence: nil)))
        let front = Front()
        taps.front = front
        taps.openPending()
        #expect(front.events.map(\.event) == ["e2"])
    }

    @Test func aReminderInFrontIsShownAndOtherNoticesAreNot() {
        #expect(NotificationTaps.presentation(identifier: EventRequest.reminderPrefix + "e1") == [.banner, .list, .sound])
        #expect(NotificationTaps.presentation(identifier: NoticePlan.identifierPrefix + "a1.1").isEmpty)
    }
}
