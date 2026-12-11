// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

@MainActor @Suite struct DoNotDisturbTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func doNotDisturbEndsByItself() {
        let dnd = DoNotDisturb.untilOneHour(from: start)
        #expect(dnd.isActive(at: start))
        #expect(dnd.isActive(at: start.addingTimeInterval(3599)))
        #expect(!dnd.isActive(at: start.addingTimeInterval(3601)))
        #expect(!DoNotDisturb().isActive(at: start))
    }

    @Test func untilTomorrowMorningIsEightNextDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let evening = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 22, minute: 30)))
        let until = try #require(DoNotDisturb.untilTomorrowMorning(from: evening, calendar: calendar).until)
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: until)
        #expect((parts.day, parts.hour, parts.minute) == (17, 8, 0))
    }

    /// The bell checks the choice the owner made, also in its last hour.
    @Test func theCheckMarkIsTheChoiceMade() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let evening = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 22, minute: 30)))
        let tomorrow = DoNotDisturb.untilTomorrowMorning(from: evening, calendar: calendar)
        let morning = try #require(tomorrow.until)
        #expect(tomorrow.choice(at: evening) == .tomorrowMorning)
        #expect(tomorrow.choice(at: morning.addingTimeInterval(-1_800)) == .tomorrowMorning)
        #expect(tomorrow.choice(at: morning.addingTimeInterval(1)) == nil)
        let hour = DoNotDisturb.untilOneHour(from: evening)
        #expect(hour.choice(at: evening) == .oneHour)
        #expect(DoNotDisturb().choice(at: evening) == nil)
    }

    /// The choice is kept with the value; one stored before it was kept still reads, its choice told by
    /// the time left.
    @Test func theChoiceIsKeptAndOldValuesStillRead() throws {
        let defaults = try #require(UserDefaults(suiteName: "dnd-\(UUID().uuidString)"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let tomorrow = DoNotDisturb.untilTomorrowMorning(from: start, calendar: calendar)
        DoNotDisturbDefaults.save(tomorrow, to: defaults)
        let until = try #require(tomorrow.until)
        #expect(DoNotDisturbDefaults.load(from: defaults).choice(at: until.addingTimeInterval(-60)) == .tomorrowMorning)
        let old = Data(#"{"until":\#(start.addingTimeInterval(7_200).timeIntervalSinceReferenceDate)}"#.utf8)
        defaults.set(old, forKey: DoNotDisturb.defaultsKey)
        let read = DoNotDisturbDefaults.load(from: defaults)
        #expect(read.until == start.addingTimeInterval(7_200))
        #expect(read.choice(at: start) == .tomorrowMorning)
        #expect(read.choice(at: start.addingTimeInterval(3_700)) == .oneHour)
    }

    @Test func itIsKeptInTheSharedDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: "dnd-\(UUID().uuidString)"))
        #expect(!DoNotDisturbDefaults.load(from: defaults).isActive(at: start))
        DoNotDisturbDefaults.save(.untilOneHour(from: start), to: defaults)
        #expect(DoNotDisturbDefaults.load(from: defaults).isActive(at: start))
    }

    @Test func theBellWritesTheStoredValue() throws {
        let defaults = try #require(UserDefaults(suiteName: "dnd-\(UUID().uuidString)"))
        let app = AppModel()
        app.push.setDoNotDisturb(.untilOneHour(from: Date()), defaults: defaults)
        #expect(app.push.doNotDisturb(defaults: defaults).isActive(at: Date()))
        app.push.setDoNotDisturb(DoNotDisturb(), defaults: defaults)
        #expect(!app.push.doNotDisturb(defaults: defaults).isActive(at: Date()))
    }

    /// Turning the bell on or off, and its end coming by itself, has the engine hand the reminders
    /// over again (`sync.reminders_again`), so the ones already with the phone are quieted or get
    /// their sound back.
    @Test func theBellPlansTheRemindersAgain() async throws {
        let defaults = try #require(UserDefaults(suiteName: "dnd-\(UUID().uuidString)"))
        let world = try await MailWorld.make()
        let app = world.app
        // The app's clock stands still until the bell's end is waited for, then moves past it: how
        // long the machine takes between the steps changes nothing.
        let clock = StillClock(start)
        app.now = { clock.date }
        app.push.doNotDisturbWait = { until in clock.move(to: until.addingTimeInterval(1)) }
        app.push.setDoNotDisturb(.untilOneHour(from: start), defaults: defaults)
        #expect(app.push.doNotDisturbValue.isActive(at: start))
        await app.push.doNotDisturbReplan?.value
        #expect(await world.commands("sync.reminders_again").count == 1)
        await app.push.doNotDisturbEnd?.value
        await app.push.doNotDisturbReplan?.value
        #expect(!app.push.doNotDisturbValue.isActive(at: clock.date))
        #expect(await world.commands("sync.reminders_again").count == 2)
        app.push.setDoNotDisturb(DoNotDisturb(), defaults: defaults)
        await app.push.doNotDisturbReplan?.value
        #expect(await world.commands("sync.reminders_again").count == 3)
    }

    /// The engine hears the bell as the app starts too: a value set before the engine kept it, or
    /// told while it was away, reaches it; off clears what it kept.
    @Test func theEngineHearsTheBellAtStart() async throws {
        let hour = DoNotDisturb.untilOneHour(from: Date())
        let until = try #require(hour.until)
        let stale = ISO8601DateFormatter().string(from: until.addingTimeInterval(7_200))
        for (bell, told) in [(hour, ISO8601DateFormatter().string(from: until)), (DoNotDisturb(), "")] {
            let world = try await MailWorld.make(prepare: { $0.push.doNotDisturbValue = bell }) { mail in
                await mail.changeAccounts { $0.settings["do_not_disturb"] = .string(stale) }
            }
            var sets: [JSONValue] = []
            try await world.until("the bell told the engine") {
                sets = await world.engine.settingsRequests.filter { $0["key"]?.string == "do_not_disturb" }
                return !sets.isEmpty
            }
            #expect(sets.last?["value"]?.string == told)
        }
    }

    /// A bell the engine refuses to keep is told, and the next one it keeps clears that.
    @Test func aBellTheEngineRefusesIsTold() async throws {
        let defaults = try #require(UserDefaults(suiteName: "dnd-\(UUID().uuidString)"))
        let world = try await MailWorld.make()
        let app = world.app
        await world.mail.changeAccounts { $0.refusedSettings["do_not_disturb"] = "server_failed" }
        app.push.setDoNotDisturb(.untilOneHour(from: Date()), defaults: defaults)
        await app.push.doNotDisturbReplan?.value
        #expect(app.push.doNotDisturbNotTold)
        await world.mail.changeAccounts { $0.refusedSettings["do_not_disturb"] = nil }
        app.push.setDoNotDisturb(DoNotDisturb(), defaults: defaults)
        await app.push.doNotDisturbReplan?.value
        #expect(!app.push.doNotDisturbNotTold)
    }

    /// The bell's choice is the engine's too (`do_not_disturb`), so a daemon that announces new mail
    /// and shows reminders itself (the Mac's) keeps quiet with it; turning it off clears it.
    @Test func theBellTellsTheEngine() async throws {
        let defaults = try #require(UserDefaults(suiteName: "dnd-\(UUID().uuidString)"))
        let world = try await MailWorld.make()
        let app = world.app
        let hour = DoNotDisturb.untilOneHour(from: Date())
        app.push.setDoNotDisturb(hour, defaults: defaults)
        await app.push.doNotDisturbReplan?.value
        let until = try #require(hour.until)
        var sets = await world.engine.settingsRequests.filter { $0["key"]?.string == "do_not_disturb" }
        #expect(sets.last?["value"]?.string == ISO8601DateFormatter().string(from: until))
        app.push.setDoNotDisturb(DoNotDisturb(), defaults: defaults)
        await app.push.doNotDisturbReplan?.value
        sets = await world.engine.settingsRequests.filter { $0["key"]?.string == "do_not_disturb" }
        #expect(sets.last?["value"]?.string == "")
    }
}

/// A clock a test moves by hand.
private final class StillClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ date: Date) { value = date }

    var date: Date { lock.withLock { value } }

    func move(to date: Date) { lock.withLock { value = date } }
}
