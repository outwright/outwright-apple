// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Security
import Testing

@Suite struct PlatformCodesTests {
    @Test func aKeychainReadIsMappedFromWhatTheKeychainAnswered() {
        let password = Data("pw".utf8)
        #expect(PlatformCodes.secretsRead(status: errSecSuccess, data: password) == .found(password))
        #expect(PlatformCodes.secretsRead(status: errSecSuccess, data: nil) == .missing)
        #expect(PlatformCodes.secretsRead(status: errSecSuccess, data: Data()) == .missing)
        #expect(PlatformCodes.secretsRead(status: errSecItemNotFound, data: nil) == .missing)
        // Locked (before the first unlock), never missing: the engine must not make a new secret.
        #expect(PlatformCodes.secretsRead(status: errSecInteractionNotAllowed, data: nil) == .locked)
        #expect(PlatformCodes.secretsRead(status: errSecAuthFailed, data: nil) == .failed(errSecAuthFailed))
    }

    @Test func anAppAttestKeyIsMadeOnlyWhenNoneIsKept() {
        let kept = PlatformCodes.secretsRead(status: errSecSuccess, data: Data("key-1".utf8))
        #expect(PlatformCodes.attestKey(kept) == .use("key-1"))
        #expect(PlatformCodes.attestKey(.missing) == .make)
        // A locked or failing keychain keeps the key it may hold: the relay knows the device by it.
        #expect(PlatformCodes.attestKey(.locked) == .refuse)
        #expect(PlatformCodes.attestKey(.failed(errSecAuthFailed)) == .refuse)
        #expect(PlatformCodes.attestKey(.found(Data([0xFF, 0xFE]))) == .refuse)
    }

    @Test func aReminderAlreadyPastIsNotShown() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(PlatformCodes.reminderDelay(fire: now.addingTimeInterval(-1), now: now) == nil)
        #expect(PlatformCodes.reminderDelay(fire: now, now: now) == nil)
        #expect(PlatformCodes.reminderDelay(fire: now.addingTimeInterval(90), now: now) == 90)
    }

    @Test func aRemindersTimesAreWrittenInThePhonesLanguageAndClock() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        // 2026-11-06 15:00 to 16:00 in Stockholm.
        let start = 1_793_973_600
        let info = ["start": "\(start)", "end": "\(start + 3600)", "place": "Room 4"]
        let now = Date(timeIntervalSince1970: TimeInterval(start - 7200))
        let american = PlatformCodes.reminderBody(
            info: info, fallback: "x", now: now, locale: Locale(identifier: "en_US"), zone: zone)
        let swedish = PlatformCodes.reminderBody(
            info: info, fallback: "x", now: now, locale: Locale(identifier: "sv_SE"), zone: zone)
        #expect(american.contains("3:00") && american.contains("PM") && american.hasSuffix("Room 4"))
        #expect(swedish.contains("15:00") && swedish.contains("16:00") && !swedish.contains("PM"))
        // Another day names its day.
        let earlier = Date(timeIntervalSince1970: TimeInterval(start - 86_400 * 2))
        let later = PlatformCodes.reminderBody(
            info: info, fallback: "x", now: earlier, locale: Locale(identifier: "en_US"), zone: zone)
        #expect(later.contains("Nov") && later.contains("6"))
        #expect(!american.contains("Nov"))
    }

    @Test func anAllDayReminderNamesItsDayAndAReminderWithoutTimesKeepsTheEnginesText() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let now = Date(timeIntervalSince1970: 1_793_952_000)
        let allDay = PlatformCodes.reminderBody(
            info: ["day": "2026-11-08"], fallback: "x", now: now, locale: Locale(identifier: "en_US"), zone: zone)
        #expect(allDay.contains("Nov") && allDay.contains("8") && !allDay.contains(":"))
        #expect(
            PlatformCodes.reminderBody(info: [:], fallback: "09:00–10:00", now: now, locale: .current, zone: zone)
                == "09:00–10:00")
        #expect(
            PlatformCodes.reminderBody(info: ["start": "x", "end": "1"], fallback: "kept", now: now, locale: .current, zone: zone)
                == "kept")
    }

    @Test func notificationInfoRoundTripsAndDropsWhatIsNotText() {
        let info = PlatformCodes.notificationInfo(#"{"account":"a1","event":"e3","n":4}"#)
        #expect(info == ["account": "a1", "event": "e3"])
        #expect(PlatformCodes.notificationInfo("not json").isEmpty)
        #expect(PlatformCodes.notificationInfo(String(repeating: "x", count: 10_000)).isEmpty)
    }
}
