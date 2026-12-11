// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// What the calendar's choices offer: the answer dialog's buttons, the reminders, the time zones a
/// search finds.
@MainActor @Suite struct CalendarChoicesTests {
    private func offered(_ occurrence: EventScope?, _ canWithhold: Bool) -> [[String]] {
        RSVPControl.choices(occurrence: occurrence, canWithholdReply: canWithhold).map {
            [$0.scope == .event ? "series" : "occurrence", $0.sends ? "sends" : "quiet"]
        }
    }

    /// Each open question doubles the buttons: which events, and whether the reply goes.
    @Test func theDialogOffersEveryOpenQuestionsAnswers() {
        let one = EventScope.occurrence("20261110T090000Z")
        #expect(offered(one, true) == [
            ["occurrence", "sends"], ["occurrence", "quiet"], ["series", "sends"], ["series", "quiet"],
        ])
        #expect(offered(one, false) == [["occurrence", "sends"], ["series", "sends"]])
        #expect(offered(nil, true) == [["series", "sends"], ["series", "quiet"]])
        #expect(offered(nil, false) == [["series", "sends"]])
        #expect(RSVPControl.choices(occurrence: one, canWithholdReply: false).first?.scope == one)
    }

    @Test func anAnswerGoesAtOnceOnlyWithNothingToAsk() {
        #expect(RSVPControl.answersAtOnce(occurrence: nil, canWithholdReply: false, canComment: false))
        #expect(!RSVPControl.answersAtOnce(occurrence: .occurrence("x"), canWithholdReply: false, canComment: false))
        #expect(!RSVPControl.answersAtOnce(occurrence: nil, canWithholdReply: true, canComment: false))
        #expect(!RSVPControl.answersAtOnce(occurrence: nil, canWithholdReply: false, canComment: true))
    }

    @Test func anUnusualReminderIsOfferedBesideTheUsualOnes() {
        #expect(EventEditorView.reminderChoices(current: 15) == EventEditorView.reminders)
        #expect(EventEditorView.reminderChoices(current: nil) == EventEditorView.reminders)
        let odd = EventEditorView.reminderChoices(current: 45)
        #expect(odd.last == 45)
        #expect(odd.count == EventEditorView.reminders.count + 1)
    }

    @Test func aZoneIsFoundByItsIdentifierWithSpaces() {
        #expect(ZonePicker.matching("").count == TimeZone.knownTimeZoneIdentifiers.count)
        #expect(ZonePicker.matching("  STOCKHOLM ").contains("Europe/Stockholm"))
        #expect(ZonePicker.matching("new york").contains("America/New_York"))
        #expect(!ZonePicker.matching("stockholm").contains("America/New_York"))
        #expect(ZonePicker.matching("no such place anywhere").isEmpty)
    }
}
