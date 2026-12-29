// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Testing

@testable import OutwrightUI

private final class Marker {}
private final class Thing {}

/// How the app words, dates and draws what it shows, on synthetic input and no engine: device
/// wording, the interface's text, initials, the day groupings and row labels of a list, release
/// notes, CSS colours, what a name or a link may show, and how big a sheet may be.
@MainActor @Suite struct StyleAndTextTests {
    private static let notes = """
        # Release notes: iPhone and iPad

        ## Unreleased

        - Not out yet.

        ## 0.2.4 (2026-12-01)

        A note from us.

        - Change.

        ## 0.2.3 (2026-11-21)

        - Older change.

        ## 0.2.2 (2026-11-20)

        Only a message.

        ## 0.2.1 (2026-11-19)

        """

    private func row(_ id: Int64, _ date: Date) -> MailRow {
        MailRow(id: "m\(id)", thread: "t\(id)", account: "a", folder: "f1", date: date, from: MailAddress(email: "bo@example.org"))
    }

    private func calendar(_ zone: String = "Europe/Stockholm", locale: String = "sv_SE") throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: locale)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        return calendar
    }

    private func version(_ text: String) throws -> NotesVersion { try #require(NotesVersion(text)) }

    private static func sorted(_ rows: [MailRow]) -> [MailRow] {
        rows.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id > $1.id }
    }

    @Test(.scenario) func wordsAndNames() async throws {
        try await step("the Mac and the iPad are named where the phone was") {
            let text = "The change couldn't be saved on this phone."
            #expect(DeviceKind.phone.naming(text) == text)
            #expect(DeviceKind.pad.naming(text) == "The change couldn't be saved on this iPad.")
            #expect(DeviceKind.mac.naming(text) == "The change couldn't be saved on this Mac.")
            #expect(DeviceKind.mac.naming("Mail couldn't be read from this phone's storage.") == "Mail couldn't be read from this Mac's storage.")
            #expect(DeviceKind.pad.naming("This address is already on the phone.") == "This address is already on the iPad.")
            #expect(DeviceKind.pad.naming("The iPhone's Contacts didn't take the change.") == "The iPad's Contacts didn't take the change.")
            #expect(DeviceKind.mac.naming("Save contacts to iPhone") == "Save contacts to Mac")
        }
        try await step("the interface's text is the key's in the language asked for, and the key itself where there is none") {
            let english = Locale(identifier: "en_US")
            let swedish = Locale(identifier: "sv_SE")
            #expect(L10n.string("Inbox", locale: english) == "Inbox")
            #expect(L10n.string("Inbox", locale: swedish) != "Inbox")
            #expect(L10n.string("A key no catalog holds", locale: swedish) == "A key no catalog holds")
            #expect(L10n.string("A key no catalog holds") == "A key no catalog holds")
        }
        try await step("a thing is made once however often asked for, and making a view makes no model") {
            var made = 0
            let once = MadeOnce<Thing>()
            let first = once { made += 1; return Thing() }
            for _ in 0..<10 { #expect(once { made += 1; return Thing() } === first) }
            #expect(made == 1)
            let world = try await MailWorld.make()
            defer { world.close() }
            var models = 0
            @MainActor func model() -> ThreadModel {
                models += 1
                return ThreadModel(app: world.app, message: "m1")
            }
            for _ in 0..<10 { _ = MessageView(app: world.app, model: model(), inMacPane: true) }
            #expect(models == 0)
        }
        try await step("an alert is up while its item is there and dismissing clears it") {
            final class Holder { var problem: String? }
            let holder = Holder()
            let item = Binding { holder.problem } set: { holder.problem = $0 }
            let isPresented = Binding(presenting: item)
            #expect(!isPresented.wrappedValue)
            holder.problem = "too large"
            #expect(isPresented.wrappedValue)
            isPresented.wrappedValue = true
            #expect(holder.problem == "too large")
            isPresented.wrappedValue = false
            #expect(holder.problem == nil)
        }
        try await step("a person's initials are up to two letters from the name, else the address's first, and numbers only where asked") {
            #expect(Avatar.initials(name: "Support Team 24", email: "support@example.org") == "ST")
            #expect(Avatar.initials(name: "Maja Ek", email: "x@example.org") == "ME")
            #expect(Avatar.initials(name: "Åsa", email: "x@example.org") == "Å")
            #expect(Avatar.initials(name: "李 小龍", email: "x@example.org") == "李小")
            #expect(Avatar.initials(name: "Bo (work) Ek", email: "x@example.org") == "BE")
            #expect(Avatar.initials(name: "", email: "bo@example.org") == "B")
            #expect(Avatar.initials(name: nil, email: "") == "?")
            #expect(Avatar.initials(name: "42letters", email: "x@example.org", numbers: true) == "4")
            #expect(Avatar.initials(name: "42letters", email: "x@example.org") == "X")
        }
        try await step("a bidi control never steers a name or a file name, a link shows its real host, and a chip shows the address when the name is one") {
            let steering = ["\u{202E}", "\u{202D}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{200E}", "\u{200F}", "\u{061C}"]
            func steers(_ text: String) -> Bool { steering.contains { text.contains($0) } }
            let turned = "Invoice \u{202E}fdp.exe\u{2066}"
            let message = MailRow(
                id: "m1", thread: "t1", account: "a1", folder: "inbox", date: Date(timeIntervalSince1970: 1_800_000_000),
                from: MailAddress(name: turned, email: "bo@example.org"), subject: turned)
            #expect(!steers(message.senderName) && message.senderName.contains("Invoice"))
            #expect(!steers(message.shownSubject) && message.shownSubject.contains("fdp.exe"))
            let part = MailPart(index: 0, name: "photo\u{202E}gnp.exe", type: "image/png", size: 8, contentID: nil)
            #expect(part.shownName == "photognp.exe" && AttachmentFiles.safeName("photo\u{202E}gnp.exe") == "photognp.exe")
            for control in steering { #expect(!steers(AttachmentFiles.safeName("a\(control)b.pdf"))) }
            // A long name cut right after a space does not end in one.
            let stem = String(repeating: "å", count: 99)
            #expect(AttachmentFiles.safeName(stem + "  bbbbbbbbbb") == stem)
            let long = try #require(URL(string: "https://evil.example/" + String(repeating: "www.bank.example/", count: 400)))
            #expect(LinkConfirmation.host(of: long) == "evil.example")
            #expect(LinkConfirmation.host(of: try #require(URL(string: "https://www.bank.example:443@evil.example/login"))) == "evil.example")
            #expect(LinkConfirmation.host(of: try #require(URL(string: "mailto:bo@example.org"))) == nil)
            let posing = MailAddress(name: "ceo@example.org", email: "x@attacker.example")
            #expect(posing.chipText == "x@attacker.example" && FoldedFields.names([posing]) == "x@attacker.example")
            #expect(MailAddress(name: "Bo Ek", email: "bo@example.org").chipText == "Bo Ek")
            #expect(MailAddress(name: "", email: "bo@example.org").chipText == "bo@example.org")
        }
        try await step("a name finds the person by any of its words or the address, and a sheet fits a small window and keeps its size in a big one") {
            #expect(PeopleIndex.matches(name: "Anna Svensson", email: "a.s@example.org", "anna s"))
            #expect(PeopleIndex.matches(name: "Anna Svensson", email: "a.s@example.org", "Sven ann"))
            #expect(PeopleIndex.matches(name: "Anna Svensson", email: "a.s@example.org", "a.s@"))
            #expect(!PeopleIndex.matches(name: "Anna Svensson", email: "a.s@example.org", "anna b"))
            for size in [SheetSize.form, .card] {
                for room in [CGFloat(560), 460, 300] {
                    let fitted = size.fitted(in: room)
                    #expect(fitted.minimum.height < room && fitted.ideal.height < room && fitted.minimum.height <= fitted.ideal.height)
                    #expect(fitted.minimum.width == size.minimum.width && fitted.ideal.width == size.ideal.width)
                }
                for room in [CGFloat?(1200), nil] {
                    let fitted = size.fitted(in: room)
                    #expect(fitted.minimum == size.minimum && fitted.ideal == size.ideal)
                }
            }
        }
        try await step("a row is spoken with its sender, subject, time and preview, and each state only when it has it, in each language") {
            let english = Locale(identifier: "en_US")
            let swedish = Locale(identifier: "sv_SE")
            func message(read: Bool = true, flagged: Bool = false, attachment: Bool = false, invitation: Bool = false, count: Int = 1) -> MailRow {
                MailRow(
                    id: "m1", thread: "t1", account: "a", folder: "f1", date: Date(),
                    from: MailAddress(name: "Maja Ek", email: "maja@example.org"), subject: "Board meeting",
                    preview: "See you at seven.", unread: !read, flagged: flagged, hasAttachments: attachment,
                    invitation: invitation, threadCount: count)
            }
            func label(_ row: MailRow, _ locale: Locale) -> String { RowAccessibility.label(row, time: "7:53 PM", locale: locale) }
            for part in ["Maja Ek", "Board meeting", "7:53 PM", "See you at seven."] { #expect(label(message(), english).contains(part)) }
            let states: [(String, MailRow)] = [
                ("Flagged (row)", message(flagged: true)), ("Unread (row)", message(read: false)),
                ("Has attachment (row)", message(attachment: true)), ("Invitation (row)", message(invitation: true))
            ]
            for (key, row) in states {
                for locale in [english, swedish] {
                    let word = L10n.string(key, locale: locale)
                    #expect(label(row, locale).contains(word) && !label(message(), locale).contains(word), "\(key) in \(locale.identifier)")
                }
                #expect(L10n.string(key, locale: swedish) != L10n.string(key, locale: english), "\(key) has Swedish")
            }
            #expect(label(message(count: 3), english).contains("3") && !label(message(count: 1), english).contains("1"))
        }
    }

    @Test(.scenario) func daysAndLabels() async throws {
        let stockholm = try calendar()
        let now = try #require(stockholm.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 15)))
        let sent = try #require(stockholm.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 9, minute: 20)))

        try await step("rows group into today, yesterday, the weekday and the date, in the language of the calendar") {
            func day(_ offset: Int, hour: Int = 9) throws -> Date {
                let start = try #require(stockholm.date(byAdding: .day, value: offset, to: stockholm.startOfDay(for: now)))
                return try #require(stockholm.date(byAdding: .hour, value: hour, to: start))
            }
            let rows = [row(1, try day(0, hour: 14)), row(2, try day(0, hour: 8)), row(3, try day(-1)), row(4, try day(-3)), row(5, try day(-30))]
            let sections = DaySections.group(rows, now: now, calendar: stockholm)
            #expect(sections.prefix(3).map(\.title) == ["I dag", "I går", "tisdag"] && sections.count == 4)
            #expect(sections.map { $0.rows.map(\.id) } == [["m1", "m2"], ["m3"], ["m4"], ["m5"]])
            let english = try calendar(locale: "en_US")
            #expect(DaySections.group([row(1, now), row(2, now.addingTimeInterval(-86_400))], now: now, calendar: english).map(\.title) == ["Today", "Yesterday"])
        }
        try await step("changed rows regroup only their days, an emptied day goes, and an untouched day is the same value") {
            let english = try calendar(locale: "en_US")
            var rows = (0..<40).map { row(Int64($0), now.addingTimeInterval(-Double($0) * 6 * 3_600 - 1_800)) }
            var grouping = DayGrouping()
            grouping.regroup(Self.sorted(rows), now: now, calendar: english)
            let untouched = grouping.sections
            let emptied = try #require(english.date(byAdding: .day, value: -5, to: english.startOfDay(for: now)))
            let removed = rows.enumerated().filter { $0.offset % 7 == 3 || english.startOfDay(for: $0.element.date) == emptied }.map(\.element)
            let added = [1, 30, 75, 200, 250, 270, 285].enumerated().map { index, hours in
                row(Int64(40 + index), now.addingTimeInterval(-Double(hours) * 3_600))
            }
            let out = Set(removed.map(\.id))
            rows.removeAll { out.contains($0.id) }
            rows += added
            grouping.apply(removing: removed, inserting: added, now: now, calendar: english)
            #expect(grouping.sections == DaySections.group(Self.sorted(rows), now: now, calendar: english))
            #expect(!grouping.sections.contains { $0.id == emptied })
            let changedDays = Set((removed + added).map { english.startOfDay(for: $0.date) })
            #expect(untouched.contains { !changedDays.contains($0.id) })
            for section in untouched where !changedDays.contains(section.id) {
                #expect(grouping.sections.first { $0.id == section.id } == section)
            }
        }
        try await step("every row carries its label, a label follows the day and the zone, and an older message's reading label has its time") {
            let january = try #require(stockholm.date(from: DateComponents(year: 2026, month: 1, day: 3, hour: 15)))
            let rows = Self.sorted(stride(from: -24 * 100, through: 12, by: 7).enumerated().map { index, hours in
                row(Int64(index), january.addingTimeInterval(Double(hours) * 3_600))
            })
            var many = DayGrouping()
            many.regroup(Array(rows.prefix(60)), now: january, calendar: stockholm)
            many.apply(removing: [], inserting: Array(rows.dropFirst(60)), now: january, calendar: stockholm)
            for section in many.sections {
                #expect(section.labels.count == section.rows.count)
                for row in section.rows { #expect(section.labels[row.id] == DaySections.rowLabel(row.date, now: january, calendar: stockholm)) }
            }
            var grouping = DayGrouping()
            grouping.regroup([row(1, sent)], now: now, calendar: stockholm)
            #expect(grouping.sections.first?.labels["m1"] == "09:20")
            let tomorrow = now.addingTimeInterval(86_400)
            grouping.apply(removing: [], inserting: [], now: tomorrow, calendar: stockholm)
            #expect(grouping.sections.first?.labels["m1"] != "09:20")
            let london = try calendar("Europe/London")
            let today = try #require(stockholm.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 9, minute: 20)))
            grouping.regroup([row(2, today)], now: tomorrow, calendar: stockholm)
            #expect(grouping.isStale(now: tomorrow, calendar: london))
            grouping.apply(removing: [], inserting: [], now: tomorrow, calendar: london)
            #expect(grouping.sections.first?.labels["m2"] == "08:20")
            let older = try #require(stockholm.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 9, minute: 20)))
            let later = try #require(stockholm.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 15)))
            let reading = DaySections.readingLabel(older, now: later, calendar: stockholm)
            #expect(reading.contains("09:20") && reading.contains("12"))
            let same = try #require(stockholm.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 9, minute: 20)))
            #expect(DaySections.readingLabel(same, now: later, calendar: stockholm) == "09:20")
        }
        try await step("a kept label is the one worked out, and follows the day, the zone, the language, the calendar and the hour cycle") {
            var labels = RowLabels()
            for hours in stride(from: -24 * 100, through: 12, by: 7) {
                let date = now.addingTimeInterval(Double(hours) * 3_600)
                let worked = DaySections.rowLabel(date, now: now, calendar: stockholm)
                #expect(labels.label(date, now: now, calendar: stockholm) == worked)
                #expect(labels.label(date, now: now, calendar: stockholm) == worked)
            }
            let late = try #require(stockholm.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 50)))
            let morning = try #require(stockholm.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 9, minute: 20)))
            var daily = RowLabels()
            #expect(daily.label(morning, now: late, calendar: stockholm) == "09:20")
            let after = late.addingTimeInterval(20 * 60)
            #expect(daily.label(morning, now: after, calendar: stockholm) == DaySections.rowLabel(morning, now: after, calendar: stockholm))
            #expect(daily.label(morning, now: after, calendar: stockholm) != "09:20")
            var zones = RowLabels()
            #expect(zones.label(sent, now: now, calendar: stockholm) == "09:20")
            #expect(zones.label(sent, now: now, calendar: try calendar("Europe/London")) == "08:20")
            let english = try calendar(locale: "en_US")
            let yesterday = sent.addingTimeInterval(-24 * 3_600)
            #expect(zones.label(yesterday, now: now, calendar: english) == DaySections.rowLabel(yesterday, now: now, calendar: english))
            #expect(zones.label(yesterday, now: now, calendar: english) != zones.label(yesterday, now: now, calendar: stockholm))
            var buddhist = Calendar(identifier: .buddhist)
            buddhist.locale = stockholm.locale
            buddhist.timeZone = stockholm.timeZone
            let old = try #require(stockholm.date(from: DateComponents(year: 2024, month: 3, day: 2, hour: 9)))
            #expect(zones.label(old, now: now, calendar: buddhist) == DaySections.rowLabel(old, now: now, calendar: buddhist))
            #expect(zones.label(old, now: now, calendar: buddhist) != zones.label(old, now: now, calendar: stockholm))
            var cycle = try calendar()
            let afternoon = try #require(cycle.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 14, minute: 20)))
            var parts = Locale.Components(identifier: "en_US")
            parts.hourCycle = .oneToTwelve
            cycle.locale = Locale(components: parts)
            let twelve = zones.label(afternoon, now: now, calendar: cycle)
            parts.hourCycle = .zeroToTwentyThree
            cycle.locale = Locale(components: parts)
            let twentyFour = zones.label(afternoon, now: now, calendar: cycle)
            #expect(twelve.contains("2") && !twelve.contains("14") && twentyFour.contains("14"))
        }
        try await step("a locale change drops what was made before") {
            var chatham = Calendar(identifier: .gregorian)
            chatham.locale = Locale(identifier: "is_IS")
            chatham.timeZone = try #require(TimeZone(identifier: "Pacific/Chatham"))
            let here = try #require(chatham.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 15)))
            let mail = try #require(chatham.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 9, minute: 20)))
            let right = DaySections.rowLabel(mail, now: here, calendar: chatham)
            let stale = DateFormatter()
            stale.dateFormat = "'stale'"
            DaySections.keep(stale, template: "jmm", calendar: chatham)
            var labels = RowLabels()
            #expect(labels.label(mail, now: here, calendar: chatham) == "stale")
            NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
            #expect(DaySections.rowLabel(mail, now: here, calendar: chatham) == right)
            #expect(labels.label(mail, now: here, calendar: chatham) == right)
        }
    }

    @Test(.scenario) func releaseNotesAndColours() async throws {
        func text(_ blocks: [HelpBlock]) -> [String] {
            blocks.map { block in
                switch block {
                case .heading(_, let line), .paragraph(let line): String(line.characters)
                case .bullets(let items), .numbered(let items): items.map { String($0.characters) }.joined(separator: "|")
                case .code(let code): code
                }
            }
        }

        try await step("a version's notes are shown as written with its message and changes, subheadings are text, and the next release's text is read too") {
            let read = try ReleaseNotes.read(Self.notes)
            let found = read.notes(after: try version("0.2.3"), through: try version("0.2.4"))
            #expect(found.map(\.version) == [try version("0.2.4")])
            #expect(text(found.first?.blocks ?? []) == ["A note from us.", "Change."])
            let sub = try ReleaseNotes.read(
                "## 0.2.4 (2026-12-01)\n\n- Change.\n\n### Message\n\nHello.\n\n### Message (sv)\n\n### What to Test\n\nTry it.\n")
            #expect(text(sub.notes(after: nil, through: try version("0.2.4")).first?.blocks ?? []) == ["Change.", "Message", "Hello.", "Message (sv)", "What to Test", "Try it."])
            let unreleased = try #require(read.unreleased(build: "0.2.4-ba1bd03"))
            #expect(unreleased.name == "0.2.4-ba1bd03" && text(unreleased.blocks) == ["Not out yet."])
            #expect(read.unreleased(build: "dev-ba1bd03") == nil)
        }
        try await step("a version is compared by its numbers, a local build's by the release it follows, and text outside the subset is refused") {
            let local = try version("0.2.4-3-gabc123")
            let release = try version("0.2.4")
            #expect(local == release)
            let ten = try version("0.2.10")
            let nine = try version("0.2.9")
            #expect(ten > nine)
            #expect(NotesVersion("Unreleased") == nil && NotesVersion("") == nil)
            #expect(throws: ReleaseNotesError.self) { try ReleaseNotes.read("## 0.2.4 (2026-12-01)\n\n- <img src=x>\n") }
            #expect(throws: ReleaseNotesError.self) { try ReleaseNotes.read("## Unreleased\n\n| a | b |\n") }
            for bad in ["## 0.2.5(2026-12-10)\n\n- A change.\n", "## Notes\n\n- A change.\n", "## Welcome\n\nHello.\n"] {
                #expect(throws: ReleaseNotesError.self, "\(bad)") { try ReleaseNotes.read(bad) }
            }
            #expect(throws: ReleaseNotesError.missing) { try ReleaseNotes.bundled(.ios, in: Bundle(for: Marker.self)) }
        }
        try await step("a colour is read as hex in its short and long forms, as rgb() and rgba(), by name, and bad input is none") {
            #expect(RGBA("#fff") == RGBA(red: 1, green: 1, blue: 1))
            #expect(RGBA("#ff0000") == RGBA(hex: 0xff0000))
            let faded = try #require(RGBA("#ff000080"))
            #expect(abs(faded.alpha - 128.0 / 255) < 0.001 && faded.red == 1)
            #expect(RGBA("rgb(255, 0, 0)") == RGBA(hex: 0xff0000))
            #expect(RGBA("rgba(0, 0, 0, 0.5)") == RGBA(red: 0, green: 0, blue: 0, alpha: 0.5))
            #expect(RGBA("rgb(100% 0% 0% / 50%)") == RGBA(red: 1, green: 0, blue: 0, alpha: 0.5))
            #expect(RGBA(" Navy ") == RGBA(hex: 0x000080))
            #expect(RGBA("rgb(999, -5, 0)") == RGBA(red: 1, green: 0, blue: 0))
            for bad in ["", "#12", "#ggg", "rgb(1, 2)", "rgb(a, b, c)", "notacolour", "rgb(1e999, 0, 0)"] {
                #expect(RGBA(bad) == nil, "\(bad)")
            }
            #expect(RGBA(hex: 0xff0000).css(like: "#f00") == "#ff0000")
            #expect(RGBA(red: 0, green: 0, blue: 0, alpha: 0.5).css(like: "#000") == "rgba(0, 0, 0, 0.5)")
        }
    }
}
