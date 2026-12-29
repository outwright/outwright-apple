// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// Search as the owner uses it: typing, the sections under All and under each chip, the servers on
/// submit, filters, a person's mail, mail changing meanwhile, and closing.
@MainActor @Suite struct SearchScenarioTests {
    nonisolated private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func subjects(_ model: SearchModel) -> [String] {
        model.results.compactMap(\.message).map(\.subject)
    }

    @Test(.scenario) func searchThroughAnOwnersSession() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in
            let first = await mail.addAccount("anna@example.org")
            let second = await mail.addAccount("bert@example.org")
            anna = first
            for index in 1...8 {
                await mail.add(
                    index.isMultiple(of: 2) ? first : second, subject: "report \(index)", from: "bo@example.org",
                    unread: index != 3, flagged: index == 5)
            }
            await mail.add(first, subject: "old report", date: Date(timeIntervalSince1970: 1_500_000_000), onServer: true)
            await mail.changeContacts { contacts in
                let book = contacts.addBook("Contacts", account: first)
                for number in 1...3 {
                    contacts.add(
                        ContactFields(givenName: "Report\(number)", emails: [ContactEntry(value: "r\(number)@example.org")]), in: book)
                }
            }
            await mail.changeCalendar { calendar in
                let work = calendar.addCalendar("Work", account: first)
                for number in 1...3 {
                    calendar.addEvent("Report meeting \(number)", calendar: work, start: Self.now.addingTimeInterval(Double(number) * 86_400))
                }
            }
        }
        defer { world.close() }
        let defaults = try #require(UserDefaults(suiteName: "search-scenario-\(UUID().uuidString)"))
        let model = SearchModel(
            app: world.app, recents: RecentSearches(defaults: defaults), debounce: .zero, now: { Self.now },
            staged: world.app.pendingMail, limits: SearchLimits(local: 3, all: 2, people: 4, pages: 2))
        await model.peopleLoad?.value

        try await step("before typing nothing is found") {
            #expect(model.query.isEmpty && model.results.isEmpty)
            #expect(model.emptyState == .pressSearch)
        }
        try await step("typing finds mail at once, held to the local limit; under All each section is cut and says more") {
            model.query = "report"
            await model.settled()
            let sections = model.sections
            #expect(sections.allSatisfy { $0.results.count <= 2 })
            #expect(sections.first { $0.kind == .messages }?.results.count == 2)
            #expect(sections.filter { $0.kind != .suggestions }.allSatisfy { $0.hasMore })
        }
        try await step("under a chip a section is whole up to its limit") {
            model.chip = .mail
            await model.settled()
            #expect(subjects(model).count == 3, "the local limit")
            model.chip = .events
            await model.settled()
            #expect(model.results.compactMap(\.event).count == 3, "every event, whole")
            model.chip = .people
            await model.settled()
            #expect((3...4).contains(model.results.count), "the three contacts, and the sender, up to the people limit")
            model.chip = .all
            await model.settled()
        }
        try await step("submit asks the servers, which brings in the older mail; the wait shows while held") {
            defer { world.engine.release("mail.search") }
            world.engine.hold("mail.search") { $0.params["server"] == "yes" }
            model.chip = .all
            async let submitted: Void = model.submit()
            try await world.engine.whenHeld("mail.search")
            #expect(model.isAskingServers)
            world.engine.release("mail.search")
            await submitted
            await model.settled()
            #expect(!model.isAskingServers)
            #expect(await world.commands("mail.search").contains { $0.params["server"] == "yes" && $0.params["text"] == "report" })
            #expect(model.recentSearches == ["report"])
        }
        try await step("filters narrow the search, and their params go to the engine") {
            #expect(model.showsFilterRow)
            model.chip = .mail
            model.filter.unread = true
            await model.settled()
            #expect(!subjects(model).contains("report 3"))
            model.filter.flagged = true
            await model.settled()
            #expect(subjects(model) == ["report 5"])
            #expect(model.filter.count == 2)
            let params = await world.commands("mail.search").last?.params
            #expect(params?["unread"] == "yes" && params?["flagged"] == "yes")
            model.filter = SearchFilters()
            await model.settled()
        }
        try await step("mail changing meanwhile runs the search again, once for a burst") {
            let before = await world.commands("mail.search").count
            let inbox = await world.mail.folder(anna, .inbox)
            for index in 0..<5 {
                model.mailChanged(MailBroadcast(account: anna, folder: inbox, added: ["x\(index)"], threads: ["x\(index)"]))
            }
            await model.settled()
            #expect(await world.commands("mail.search").count - before >= 1)
        }
        try await step("a person's mail is theirs only, from then to, and an endless search stops after its pages") {
            let bo = SearchPerson(name: "Bo", emails: ["bo@example.org"], detail: "bo@example.org", contact: nil)
            model.query = ""
            #expect(model.choose(bo))
            await model.settled()
            #expect(model.token == bo && model.direction == .from)
            #expect(model.results.compactMap(\.message).allSatisfy { $0.from.email == "bo@example.org" })
            model.direction = .to
            await model.settled()
            #expect(subjects(model).isEmpty, "nothing was sent to Bo")
            model.removeToken()
            await model.settled()
            await world.mail.searchEndlessly()
            let before = await world.commands("mail.search").count
            #expect(model.choose(bo))
            await model.settled()
            #expect(await world.commands("mail.search").count - before < 10 * 2)
        }
        try await step("closing lets go of what the servers brought in") {
            model.close()
            await model.settled()
            #expect(await world.commands("mail.forget_found").count >= 1)
        }
    }
}
