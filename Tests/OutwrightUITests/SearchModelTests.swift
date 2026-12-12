// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// Search on the engine: mail, files, suggestions and a person's mail from its commands, the
/// servers asked on submit; people and events still from the store, by the bridge.
@MainActor @Suite struct SearchModelTests {
    nonisolated private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func recents(_ values: [String] = []) -> RecentSearches {
        let defaults = UserDefaults(suiteName: "search-\(UUID().uuidString)") ?? .standard
        let recents = RecentSearches(defaults: defaults)
        for value in values.reversed() { recents.add(value) }
        return recents
    }

    /// The engine's mail with one account, `build` adding to it.
    private func world(
        _ build: (FakeMailEngine, String) async -> Void = { _, _ in }
    ) async throws -> (MailWorld, String) {
        var account = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            await build(mail, account)
        }
        return (world, account)
    }

    private func search(
        _ world: MailWorld, recents: RecentSearches? = nil
    ) -> SearchModel {
        SearchModel(
            app: world.app, recents: recents ?? self.recents(),
            debounce: .zero, now: { Self.now }, staged: world.app.pendingMail)
    }

    /// Contacts in an address book of the account's.
    private func addContacts(_ mail: FakeMailEngine, _ account: String, _ list: [ContactFields]) async {
        await mail.changeContacts { contacts in
            let book = contacts.addBook("Contacts", account: account)
            for fields in list { contacts.add(fields, in: book) }
        }
    }

    private func subjects(_ model: SearchModel) -> [String] {
        model.results.compactMap(\.message).map(\.subject)
    }

    private var bo: SearchPerson {
        SearchPerson(name: "Bo", emails: ["bo@example.org"], detail: "bo@example.org", contact: nil)
    }

    private func searches(_ world: MailWorld) async -> [CommandRequest] {
        await world.commands("mail.search")
    }

    @Test func emptyQueryShowsRecentAndPeople() async throws {
        let (world, _) = try await world()
        await world.mail.changeCalendar { $0.people = [MailAddress(email: "bo@example.org"), MailAddress(email: "carl@example.org")] }
        let model = search(world, recents: recents(["protokoll", "budget"]))
        await model.peopleLoad?.value
        #expect(model.query.isEmpty)
        #expect(model.recentSearches == ["protokoll", "budget"])
        #expect(model.frequentPeople.map(\.email) == ["bo@example.org", "carl@example.org"])
        #expect(model.results.isEmpty)
    }

    @Test func typingFindsMessagesAndSubmitRemembersTheSearch() async throws {
        var id = ""
        let (world, _) = try await world { mail, anna in
            id = await mail.add(anna, subject: "Kallelse till möte")
            await mail.add(anna, subject: "Lunch")
        }
        let model = search(world)
        model.query = "kall"
        await model.settled()
        #expect(model.results.compactMap(\.message).map(\.id) == [id])
        #expect(await searches(world).last?.params == ["text": "kall", "limit": "100"])
        await model.submit()
        #expect(model.recentSearches == ["kall"])
    }

    @Test func aPersonsSearchSendsTheTypedWordsAsWords() async throws {
        let (world, _) = try await world()
        let model = search(world)
        _ = model.choose(bo)
        model.query = "re:x -utkast"
        await model.settled()
        let params = await searches(world).last?.params
        #expect(params?["text"] == "re:x -utkast")
        #expect(params?["people"] == "bo@example.org")
        #expect(params?["direction"] == "from")
        #expect(params?["query"] == nil)
    }

    /// A person with two addresses: their mail from either is found by one search of both, not one per address.
    @Test func aPersonsAddressesAreSearchedTogether() async throws {
        let (world, _) = try await world { mail, anna in
            await mail.add(anna, subject: "från bo", from: "bo@example.org")
            await mail.add(anna, subject: "från bo på jobbet", from: "bo.ek@work.example.org")
            await mail.add(anna, subject: "från carl", from: "carl@example.org")
        }
        let model = search(world)
        let before = await searches(world).count
        _ = model.choose(SearchPerson(name: "Bo", emails: ["bo@example.org", "bo.ek@work.example.org"], detail: "", contact: nil))
        await model.settled()
        #expect(Set(subjects(model)) == ["från bo", "från bo på jobbet"])
        let asked = await searches(world).dropFirst(before).map { $0.params["people"] }
        #expect(!asked.isEmpty && asked.allSatisfy { $0 == "bo@example.org,bo.ek@work.example.org" })
    }

    @Test func filesChipShowsAttachments() async throws {
        var id = ""
        let (world, _) = try await world { mail, anna in
            id = await mail.add(anna, subject: "Kallelse", from: "bo@example.org")
            await mail.attach(id, name: "dagordning.pdf")
        }
        let model = search(world)
        model.query = "kallelse"
        model.chip = .files
        await model.settled()
        #expect(model.results.map(\.fileName) == ["dagordning.pdf"])
        model.chip = .mail
        await model.settled()
        #expect(model.results.compactMap(\.message).map(\.id) == [id])
        #expect(model.results.allSatisfy { $0.fileName == nil })
        model.chip = .people
        await model.settled()
        #expect(model.results.compactMap(\.person).map(\.emails) == [["bo@example.org"]])
    }

    @Test func boldRangesForMatch() {
        let text = "Sv: Kallelse Delregionalt möte"
        let words = SearchModel.matchRanges(in: text, query: "kall").map { String(text[$0]) }
        #expect(words == ["Kall"])
        #expect(SearchModel.matchRanges(in: text, query: "möte del").map { String(text[$0]) } == ["Del", "möte"])
        #expect(SearchModel.matchRanges(in: text, query: "lse").isEmpty)
        let bold = SearchModel.highlighted(text, query: "kall")
        let runs = bold.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
        #expect(runs.map { String(bold[$0.range].characters) } == ["Kall"])
    }

    /// A message deleted or moved while its undo waits is left out of the results, mail and files
    /// alike; undone, it comes back.
    @Test func stagedMessagesAreLeftOut() async throws {
        var id = ""
        let (world, _) = try await world { mail, anna in
            id = await mail.add(anna, subject: "Kallelse")
            await mail.attach(id, name: "Kallelse.pdf")
        }
        let model = search(world)
        model.query = "kallelse"
        await model.settled()
        #expect(model.results.compactMap(\.message).map(\.id) == [id])
        #expect(model.results.compactMap(\.fileName) == ["Kallelse.pdf"])
        world.app.pendingMail.stage([.delete([id])], hiding: [id], text: "Deleted")
        #expect(model.results.compactMap(\.message).isEmpty)
        #expect(model.results.compactMap(\.fileName).isEmpty)
        world.app.pendingMail.undo()
        #expect(model.results.compactMap(\.message).map(\.id) == [id])
    }

    @Test func typingWaitsForAPause() async throws {
        let (world, _) = try await world { mail, anna in await mail.add(anna, subject: "Kallelse") }
        let model = SearchModel(
            app: world.app, recents: recents(), debounce: .milliseconds(200))
        model.query = "kall"
        #expect(model.results.isEmpty)
        await model.settled()
        #expect(model.results.compactMap(\.message).count == 1)
    }

    @Test func openedResultsShowBeforeTyping() async throws {
        var id = ""
        let (world, _) = try await world { mail, anna in id = await mail.add(anna, subject: "Kallelse") }
        let shared = recents()
        let model = search(world, recents: shared)
        model.opened(id)
        let again = search(world, recents: shared)
        await again.settled()
        #expect(again.recentItems.map(\.id) == [id])
    }

    @Test func anOpenedResultIsARecentItemAtOnce() async throws {
        var first = ""
        var second = ""
        let (world, _) = try await world { mail, anna in
            first = await mail.add(anna, subject: "Kallelse")
            second = await mail.add(anna, subject: "Protokoll")
        }
        let model = search(world)
        model.opened(first)
        model.opened(second)
        await model.settled()
        #expect(model.recentItems.map(\.id) == [second, first])
    }

    @Test func aRecentItemThatIsGoneLeavesWhenTheQueryIsCleared() async throws {
        var id = ""
        let (world, _) = try await world { mail, anna in id = await mail.add(anna, subject: "Kallelse") }
        let shared = recents()
        shared.addItem(id)
        let model = search(world, recents: shared)
        await model.settled()
        #expect(model.recentItems.map(\.id) == [id])
        await world.mail.remove(id)
        model.query = "kall"
        await model.settled()
        model.query = ""
        await model.settled()
        #expect(model.recentItems.isEmpty)
    }

    @Test func testSearchRerunsOnBroadcast() async throws {
        var anna = ""
        let (world, account) = try await world { mail, account in
            anna = account
            await mail.add(account, subject: "Budget 2026")
        }
        let model = search(world)
        model.query = "budget"
        await model.settled()
        #expect(subjects(model) == ["Budget 2026"])
        let added = await world.mail.add(account, subject: "Budget 2027")
        await world.broadcast(
            MailBroadcast(account: anna, folder: await world.mail.folder(anna, .inbox), added: [added], threads: ["t9"]))
        try await waitUntil { subjects(model).count == 2 }
        await model.settled()
        #expect(subjects(model) == ["Budget 2027", "Budget 2026"])
    }

    /// Many mail changes while a search shows (a sync writing) run it again once, not once each.
    @Test func aBurstOfMailChangesRunsTheSearchOnce() async throws {
        var anna = ""
        let (world, _) = try await world { mail, account in
            anna = account
            await mail.add(account, subject: "Budget 2026")
        }
        // The changes come with no suspension between them, so nothing (the wait ending on a machine
        // slowed by other work) can run in the middle of the burst.
        let model = SearchModel(
            app: world.app, recents: recents(), debounce: .seconds(1), now: { Self.now },
            staged: world.app.pendingMail)
        model.query = "budget"
        await model.settled()
        let before = await searches(world).count
        let inbox = await world.mail.folder(anna, .inbox)
        for index in 0..<5 {
            model.mailChanged(MailBroadcast(account: anna, folder: inbox, added: ["m\(index)"], threads: ["t\(index)"]))
        }
        await model.settled()
        #expect(await searches(world).count - before == 1)
    }

    @Test func submitAsksTheServersAndFindsWhatTheyBrought() async throws {
        let (world, _) = try await world { mail, anna in
            await mail.add(anna, subject: "budget gammal", date: Date(timeIntervalSince1970: 1_500_000_000), onServer: true)
        }
        let model = search(world)
        model.query = "budget"
        await model.settled()
        #expect(model.emptyState == .pressSearch)
        await model.submit()
        #expect(await searches(world).contains { $0.params["server"] == "yes" && $0.params["text"] == "budget" })
        #expect(subjects(model) == ["budget gammal"])
    }

    /// #170: what each account's search on the servers brings in shows as that account answers,
    /// while a slower account is still asked.
    @Test func eachAccountsFindsShowAsItAnswers() async throws {
        var slow = ""
        let (world, anna) = try await world { mail, anna in
            slow = await mail.addAccount("slow@example.org")
            await mail.add(anna, subject: "budget fast", date: Date(timeIntervalSince1970: 1_500_000_000), onServer: true)
            await mail.add(slow, subject: "budget slow", date: Date(timeIntervalSince1970: 1_400_000_000), onServer: true)
        }
        let (slowAnswers, answer) = AsyncStream<Void>.makeStream()
        let (mail, engine) = (world.mail, world.engine)
        await engine.setSessionScript { request, chosen, session in
            guard request.command == "mail.search", request.params["server"] == "yes" else {
                return await mail.answer(request, chosen: chosen)
            }
            let fast = await mail.bringIn(request.params, account: anna)
            let told: JSONValue = .object(["account": .string(anna), "brought_in": .array(fast.map(JSONValue.string))])
            await engine.emit(ScriptedEngine.progress("An account answered", payload: told), session: session)
            for await _ in slowAnswers { break }
            return await mail.answer(request, chosen: chosen)
        }
        let model = search(world)
        model.query = "budget"
        await model.settled()
        async let submitted: Void = model.submit()
        try await waitUntil { subjects(model) == ["budget fast"] }
        #expect(subjects(model) == ["budget fast"])
        #expect(model.isAskingServers)
        answer.yield()
        answer.finish()
        await submitted
        #expect(subjects(model) == ["budget fast", "budget slow"])
    }

    /// #170: while the servers are asked, search names the accounts still being asked; once they
    /// have answered, it names those that ran out of time.
    @Test func namesTheAccountsStillSearchedAndThoseThatDidNotFinish() async throws {
        var slow = ""
        let (world, anna) = try await world { mail, anna in
            slow = await mail.addAccount("slow@example.org")
            await mail.add(anna, subject: "budget fast", date: Date(timeIntervalSince1970: 1_500_000_000), onServer: true)
        }
        let (slowAnswers, answer) = AsyncStream<Void>.makeStream()
        let (mail, engine) = (world.mail, world.engine)
        await mail.timeOutSearches([slow])
        let asked = slow
        await engine.setSessionScript { request, chosen, session in
            guard request.command == "mail.search", request.params["server"] == "yes" else {
                return await mail.answer(request, chosen: chosen)
            }
            let asking: JSONValue = .object(["accounts": .array([.string(anna), .string(asked)])])
            await engine.emit(ScriptedEngine.progress("Searching 2 accounts", payload: asking), session: session)
            // The fast account brought nothing in: it is told all the same.
            let told: JSONValue = .object(["account": .string(anna)])
            await engine.emit(ScriptedEngine.progress("An account answered", payload: told), session: session)
            for await _ in slowAnswers { break }
            return await mail.answer(request, chosen: chosen)
        }
        let model = search(world)
        model.query = "budget"
        await model.settled()
        #expect(model.stillSearching.isEmpty)
        async let submitted: Void = model.submit()
        try await waitUntil { model.stillSearching == ["slow@example.org"] }
        #expect(model.stillSearching == ["slow@example.org"])
        #expect(model.didNotFinish.isEmpty)
        answer.yield()
        answer.finish()
        await submitted
        #expect(model.stillSearching.isEmpty)
        #expect(model.didNotFinish == ["slow@example.org"])
    }

    /// #170: the accounts named as still searched are those the engine says it asks, never every
    /// account: one it does not ask is never named, and none is named before it has said.
    @Test func namesOnlyTheAccountsTheEngineAsks() async throws {
        var slow = ""
        let (world, _) = try await world { mail, _ in
            slow = await mail.addAccount("slow@example.org")
            _ = await mail.addAccount("unasked@example.org")
        }
        let (announcements, announce) = AsyncStream<Void>.makeStream()
        let (slowAnswers, answer) = AsyncStream<Void>.makeStream()
        let (mail, engine, asked) = (world.mail, world.engine, slow)
        await engine.setSessionScript { request, chosen, session in
            guard request.command == "mail.search", request.params["server"] == "yes" else {
                return await mail.answer(request, chosen: chosen)
            }
            for await _ in announcements { break }
            let asking: JSONValue = .object(["accounts": .array([.string(asked)])])
            await engine.emit(ScriptedEngine.progress("Searching 1 account", payload: asking), session: session)
            for await _ in slowAnswers { break }
            return await mail.answer(request, chosen: chosen)
        }
        let model = search(world)
        model.query = "budget"
        await model.settled()
        async let submitted: Void = model.submit()
        try await waitUntil { model.isAskingServers }
        #expect(model.stillSearching.isEmpty)
        announce.yield()
        announce.finish()
        try await waitUntil { !model.stillSearching.isEmpty }
        #expect(model.stillSearching == ["slow@example.org"])
        answer.yield()
        answer.finish()
        await submitted
        #expect(model.stillSearching.isEmpty)
    }

    /// #170: an account whose server could not be searched is named once the search is done, apart
    /// from those that ran out of time, and the name goes with the search.
    @Test func namesTheAccountsThatCouldNotBeSearched() async throws {
        var broken = ""
        let (world, _) = try await world { mail, anna in
            broken = await mail.addAccount("broken@example.org")
            await mail.add(anna, subject: "budget fast", date: Date(timeIntervalSince1970: 1_500_000_000), onServer: true)
        }
        await world.mail.failSearches([broken])
        let model = search(world)
        model.query = "budget"
        await model.settled()
        await model.submit()
        #expect(model.couldNotSearch == ["broken@example.org"])
        #expect(model.didNotFinish.isEmpty)
        #expect(subjects(model) == ["budget fast"])
        model.query = ""
        await model.settled()
        #expect(model.couldNotSearch.isEmpty)
    }

    /// A search of the servers that failed is asked again on the next submit; one that worked is not.
    @Test func testFailedServerSearchAskedAgain() async throws {
        let (world, anna) = try await world { mail, anna in
            await mail.add(anna, subject: "budget fast", date: Date(timeIntervalSince1970: 1_500_000_000), onServer: true)
        }
        await world.mail.failSearches([anna])
        let model = search(world)
        model.query = "budget"
        await model.settled()
        await model.submit()
        #expect(model.couldNotSearch == ["anna@example.org"])
        await world.mail.failSearches([])
        await model.submit()
        #expect(subjects(model) == ["budget fast"])
        await model.submit()
        let asked = await searches(world).filter { $0.params["server"] == "yes" }
        #expect(asked.count == 2)
    }

    /// A file two of a person's addresses find (one written in two ways in their card) is listed once.
    @Test func testSearchFilesHaveNoDuplicates() async throws {
        let (world, _) = try await world { mail, anna in
            let id = await mail.add(anna, subject: "Avtal", from: "bo@example.org")
            await mail.attach(id, name: "avtal.pdf")
        }
        let model = search(world)
        _ = model.choose(SearchPerson(name: "Bo", emails: ["bo@example.org", "Bo@Example.org"], detail: "", contact: nil))
        model.chip = .files
        await model.settled()
        #expect(model.results.map(\.fileName) == ["avtal.pdf"])
    }

    /// A message's folder is named as the folder list names it: a system folder by its kind.
    @Test func testSearchShowsFolderNames() async throws {
        let (world, anna) = try await world { mail, anna in
            await mail.addFolder(anna, "INBOX.Trash", kind: .trash)
        }
        let model = search(world)
        let trash = try #require(world.app.engineFolders.first { $0.account == anna && $0.name == "INBOX.Trash" })
        #expect(model.folderName(trash.id) == FolderNames.name(trash))
        #expect(model.folderName(trash.id) != "INBOX.Trash")
    }

    /// Clearing the recent searches leaves none, here and the next time search opens.
    @Test func testRecentSearchesCanBeCleared() async throws {
        let (world, _) = try await world()
        let kept = recents(["protokoll", "budget"])
        let model = search(world, recents: kept)
        #expect(model.recentSearches == ["protokoll", "budget"])
        model.clearRecent()
        #expect(model.recentSearches.isEmpty)
        #expect(search(world, recents: kept).recentSearches.isEmpty)
    }

    @Test func serverAnswerChangesTheEmptyState() async throws {
        let (world, _) = try await world { mail, anna in await mail.add(anna, subject: "Lunch") }
        let model = search(world)
        model.query = "zzzz"
        await model.settled()
        #expect(model.emptyState == .pressSearch)
        await model.submit()
        #expect(model.emptyState == .nothingAnywhere)
    }

    /// A search the engine fails is told as a failure, never as nothing found.
    @Test func aFailedSearchIsNotNoResults() async throws {
        let (world, _) = try await world { mail, anna in await mail.add(anna, subject: "Lunch") }
        await world.mail.fail("mail.search")
        let model = search(world)
        model.query = "lunch"
        await model.settled()
        #expect(model.emptyState == .failed)
        await world.mail.succeed("mail.search")
        model.query = "lunc"
        await model.settled()
        #expect(model.emptyState == .hasResults)
    }

    /// A search on the servers the engine fails names every account as not searched.
    @Test func aFailedServerSearchNamesTheAccounts() async throws {
        let (world, _) = try await world { mail, anna in await mail.add(anna, subject: "Lunch") }
        let model = search(world)
        model.query = "budget"
        await model.settled()
        await world.mail.fail("mail.search")
        await model.submit()
        #expect(model.couldNotSearch == ["anna@example.org"])
    }

    /// A search on the servers asked while the engine is suspended names no account as not searched.
    @Test func aServerSearchOnASuspendedEngineNamesNoAccount() async throws {
        let (world, _) = try await world { mail, anna in await mail.add(anna, subject: "Lunch") }
        let model = search(world)
        model.query = "budget"
        await model.settled()
        world.app.engineSuspended = true
        await model.submit()
        world.app.engineSuspended = false
        #expect(model.couldNotSearch.isEmpty)
    }

    /// A search typed while the engine is suspended or starting is no failure: it answers later.
    @Test func aSearchOnASuspendedEngineIsNoFailure() async throws {
        let (world, _) = try await world { mail, anna in await mail.add(anna, subject: "Lunch") }
        let model = search(world)
        world.app.engineSuspended = true
        model.query = "lunch"
        await model.settled()
        #expect(!model.readFailed)
        world.app.engineSuspended = false
        world.app.engineStatus = .starting
        model.query = "lunc"
        await model.settled()
        #expect(!model.readFailed)
    }

    /// A search on the servers the engine ends as cancelled names no account as not searched.
    @Test func aCancelledServerSearchNamesNoAccount() async throws {
        let (world, _) = try await world { mail, anna in await mail.add(anna, subject: "Lunch") }
        let model = search(world)
        model.query = "budget"
        await model.settled()
        await world.mail.fail("mail.search", code: "cancelled")
        await model.submit()
        #expect(model.couldNotSearch.isEmpty)
    }

    @Test func suggestionsComeFirstThenGroupedSections() async throws {
        let (world, _) = try await world { mail, account in
            await addContacts(mail, account, [ContactFields(givenName: "Persson", emails: [ContactEntry(value: "p@example.org")])])
            await addEvents(mail, account, ["Personalmöte"])
            let id = await mail.add(account, subject: "Personal")
            await mail.attach(id, name: "personal.pdf")
            await mail.add(account, subject: "Performance")
            await mail.setVocabulary(["performance", "personal"])
        }
        let model = search(world)
        model.query = "per"
        await model.settled()
        #expect(kinds(model.results) == [.suggestion, .suggestion, .person, .message, .message, .event, .file])
        #expect(model.results.compactMap(\.suggestion) == ["performance", "personal"])
        #expect(model.sections.map(\.kind) == [.suggestions, .people, .messages, .events, .files])
        #expect(model.sections.allSatisfy { !$0.hasMore })
    }

    @Test func allCapsEachSectionAndSaysThereIsMore() async throws {
        let (world, _) = try await world { mail, account in
            await addContacts(mail, account, (1...5).map {
                ContactFields(givenName: "Möte\($0)", emails: [ContactEntry(value: "m\($0)@example.org")])
            })
            await addEvents(mail, account, (1...5).map { "Möte \($0)" })
            for index in 1...6 { await mail.add(account, subject: "möte\(index)ord") }
            await mail.setVocabulary((1...5).map { "möte\($0)ord" })
        }
        let model = search(world)
        model.query = "möte"
        await model.settled()
        let sections = model.sections
        #expect(sections.allSatisfy { $0.results.count <= 3 })
        #expect(sections.first { $0.kind == .messages }?.results.count == 3)
        #expect(sections.filter { $0.kind != .suggestions }.allSatisfy { $0.hasMore })
        model.chip = .events
        await model.settled()
        #expect(model.sections.map(\.kind) == [.events])
        #expect(model.sections.first?.results.count == 5)
        #expect(model.sections.first?.hasMore == false)
    }

    @Test func sameContactInTwoAddressBooksIsOneRow() async throws {
        let (world, _) = try await world { mail, anna in
            let bo = await mail.addAccount("bo@example.org")
            for account in [anna, bo] {
                await addContacts(mail, account, [ContactFields(givenName: "Maja", emails: [ContactEntry(value: "Maja@example.com")])])
            }
        }
        let model = search(world)
        model.query = "maja"
        model.chip = .people
        await model.settled()
        #expect(model.results.compactMap(\.person).count == 1)
    }

    @Test func contactWithoutAddressIsAPersonWithItsPhoneAsDetail() async throws {
        let (world, _) = try await world { mail, anna in
            await addContacts(mail, anna, [
                ContactFields(givenName: "Rut", phones: [ContactEntry(value: "070 111")]), ContactFields(organization: "Rutverket")
            ])
        }
        let model = search(world)
        model.query = "rut"
        await model.settled()
        let people = model.results.compactMap(\.person)
        #expect(people.map(\.name) == ["Rut", "Rutverket"])
        #expect(people.map(\.detail) == ["070 111", "Rutverket"])
        #expect(people.allSatisfy { $0.emails.isEmpty && $0.contact != nil })
    }

    @Test func correspondentWhoIsAContactIsOneRow() async throws {
        let (world, _) = try await world { mail, anna in
            await addContacts(mail, anna, [ContactFields(
                givenName: "Bo", familyName: "Berg",
                emails: [ContactEntry(value: "bo@example.org"), ContactEntry(value: "bo@work.example")])])
            // The people mail was exchanged with, as the engine knows them.
            await mail.changeCalendar {
                $0.people = [MailAddress(email: "bo@example.org"), MailAddress(name: "Bo", email: "bosse@example.org")]
            }
        }
        let model = search(world)
        await model.peopleLoad?.value
        model.query = "bo"
        model.chip = .people
        await model.settled()
        let people = model.results.compactMap(\.person)
        #expect(people.map(\.name) == ["Bo Berg", "Bo"])
        #expect(people.first?.emails == ["bo@example.org", "bo@work.example"])
        #expect(people.last?.emails == ["bosse@example.org"])
        #expect(people.last?.contact == nil)
    }

    @Test func eventsOnlyUnderAll() async throws {
        let (world, _) = try await world { mail, account in await addEvents(mail, account, ["Styrelsemöte"]) }
        let model = search(world)
        model.query = "styrelse"
        await model.settled()
        #expect(model.results.compactMap(\.event).map(\.title) == ["Styrelsemöte"])
        #expect(await world.commands("calendar.search").last?.params["query"] == "styrelse")
        for chip in [SearchChip.mail, .people, .files] {
            model.chip = chip
            await model.settled()
            #expect(model.results.compactMap(\.event).isEmpty, "\(chip)")
        }
    }

    @Test func suggestionKeepsTheEarlierWords() async throws {
        let (world, _) = try await world { mail, _ in await mail.setVocabulary(["performance"]) }
        let model = search(world)
        model.query = "årlig per"
        await model.settled()
        #expect(model.results.compactMap(\.suggestion) == ["årlig performance"])
        #expect(await world.commands("mail.suggest").last?.params["text"] == "per")
    }

    @Test func suggestionKeepsEverythingBeforeTheLastWord() async throws {
        let (world, _) = try await world { mail, _ in await mail.setVocabulary(["bank"]) }
        let model = search(world)
        model.query = "foo bar-ba"
        await model.settled()
        #expect(model.results.compactMap(\.suggestion) == ["foo bar-bank"])
    }

    // MARK: - A person's mail, filters and the servers

    @Test func choosingAPersonShowsTheirMailFromThenTo() async throws {
        let (world, _) = try await world { mail, anna in
            await mail.add(anna, subject: "från bo", from: "bo@example.org")
            await mail.add(anna, .sent, subject: "till bo", from: "anna@example.org", to: "bo@example.org")
            await mail.add(anna, subject: "från carl", from: "carl@example.org")
        }
        let model = search(world)
        #expect(model.choose(bo))
        await model.settled()
        #expect(model.token == bo)
        #expect(model.direction == .from)
        #expect(subjects(model) == ["från bo"])
        #expect(model.showsFilterRow)
        model.direction = .to
        await model.settled()
        #expect(subjects(model) == ["till bo"])
        model.removeToken()
        await model.settled()
        #expect(model.token == nil)
        #expect(model.results.isEmpty)
    }

    @Test func aPersonsMailIsTheirsOnly() async throws {
        let (world, _) = try await world { mail, anna in
            await mail.add(anna, subject: "från bo", from: "bo@example.org")
            await mail.add(anna, subject: "från jbo", from: "jbo@example.org")
        }
        let model = search(world)
        _ = model.choose(bo)
        await model.settled()
        #expect(subjects(model) == ["från bo"], "jbo@ is not bo@")
    }

    @Test func aSearchThatNeverEndsIsReadForABoundedNumberOfPages() async throws {
        let (world, _) = try await world { mail, _ in await mail.searchEndlessly() }
        let model = search(world)
        _ = model.choose(bo)
        await model.settled()
        // The engine names a next page a thousand times; each search stops after its few.
        #expect(await searches(world).count < 10 * SearchModel.maxPages)
    }

    @Test func tokenWithWordsNarrowsTheirMail() async throws {
        let (world, _) = try await world { mail, anna in
            await mail.add(anna, subject: "budget", from: "bo@example.org")
            await mail.add(anna, subject: "lunch", from: "bo@example.org")
            await mail.add(anna, subject: "budget carl", from: "carl@example.org")
        }
        let model = search(world)
        _ = model.choose(bo)
        model.query = "budg"
        await model.settled()
        #expect(subjects(model) == ["budget"])
    }

    @Test func personWithoutAddressIsNotATokenAndSaysSo() async throws {
        let (world, _) = try await world()
        let model = search(world)
        let rut = SearchPerson(name: "Rut", emails: [], detail: "070 111", contact: "c1")
        #expect(!model.choose(rut))
        #expect(model.token == nil)
    }

    @Test func eventsChipGoesWhenAPersonIsChosen() async throws {
        let (world, _) = try await world()
        let model = search(world)
        model.chip = .events
        #expect(model.chip == .events)
        #expect(model.choose(SearchPerson(address: Address(name: "Bo", email: "bo@example.org"))))
        #expect(model.chip == .all)
        #expect(!model.offeredChips.contains(.events))
    }

    @Test func tokenChipsNarrowToThePerson() async throws {
        let (world, _) = try await world { mail, anna in
            let id = await mail.add(anna, subject: "Kallelse", from: "bo@example.org")
            await mail.attach(id, name: "dagordning.pdf")
            let carls = await mail.add(anna, subject: "Kallelse carl", from: "carl@example.org")
            await mail.attach(carls, name: "carl.pdf")
        }
        let model = search(world)
        _ = model.choose(bo)
        model.chip = .people
        await model.settled()
        #expect(model.results.compactMap(\.person) == [bo])
        model.chip = .files
        await model.settled()
        #expect(model.results.map(\.fileName) == ["dagordning.pdf"])
        model.chip = .mail
        await model.settled()
        #expect(subjects(model) == ["Kallelse"])
    }

    @Test func filtersCombineAndCount() async throws {
        let (world, _) = try await world { mail, anna in
            await mail.add(anna, subject: "möte oläst")
            await mail.add(anna, subject: "möte läst flaggad", unread: false, flagged: true)
            await mail.add(anna, subject: "möte oläst flaggad", flagged: true)
        }
        let model = search(world)
        model.query = "möte"
        #expect(!model.showsFilterRow)
        await model.submit()
        #expect(model.showsFilterRow)
        model.filter.unread = true
        await model.settled()
        #expect(Set(subjects(model)) == ["möte oläst", "möte oläst flaggad"])
        model.filter.flagged = true
        await model.settled()
        #expect(subjects(model) == ["möte oläst flaggad"])
        #expect(model.filter.count == 2)
        let params = await searches(world).last?.params
        #expect(params?["text"] == "möte" && params?["unread"] == "yes" && params?["flagged"] == "yes")
    }

    @Test func olderThanSixMonthsAsksTheServersAtOnceWithBefore() async throws {
        let (world, _) = try await world { mail, anna in
            await mail.add(anna, subject: "budget ny")
            await mail.add(anna, subject: "budget gammal", onServer: true)
        }
        let model = search(world)
        model.query = "budget"
        await model.settled()
        model.olderThanSixMonths = true
        await model.settled()
        let cut = try #require(Calendar.current.date(byAdding: .month, value: -6, to: Self.now))
        let day = cut.formatted(.iso8601.year().month().day())
        let asked = await searches(world).filter { $0.params["server"] == "yes" }.map { [$0.params["text"], $0.params["before"]] }
        #expect(asked == [["budget", day]])
    }

    @Test func tokenAsksTheServersPerDirectionOnce() async throws {
        let (world, _) = try await world()
        let model = search(world)
        _ = model.choose(bo)
        await model.settled()
        model.direction = .to
        await model.settled()
        model.direction = .from
        await model.settled()
        let asked = await searches(world).filter { $0.params["server"] == "yes" }.map { [$0.params["people"], $0.params["direction"]] }
        #expect(asked == [["bo@example.org", "from"], ["bo@example.org", "to"]])
    }

    @Test func filtersGoWhenTheirRowDoes() async throws {
        let (world, _) = try await world { mail, anna in await mail.add(anna, subject: "möte", unread: false) }
        let model = search(world)
        model.query = "möte"
        await model.submit()
        model.filter.unread = true
        await model.settled()
        #expect(subjects(model).isEmpty)
        model.query = ""
        model.query = "möte"
        await model.settled()
        #expect(model.filter == SearchFilters())
        #expect(subjects(model) == ["möte"])
        _ = model.choose(bo)
        model.filter.flagged = true
        model.removeToken()
        #expect(model.filter == SearchFilters())
    }

    @Test func filesAreNotFiltered() async throws {
        let (world, _) = try await world { mail, anna in
            let id = await mail.add(anna, subject: "Kallelse", unread: false)
            await mail.attach(id, name: "dagordning.pdf")
        }
        let model = search(world)
        model.query = "kallelse"
        await model.submit()
        model.filter.unread = true
        model.chip = .files
        await model.settled()
        #expect(model.results.map(\.fileName) == ["dagordning.pdf"])
    }

    @Test func filterRowOnlyOverAllAndMail() async throws {
        let (world, _) = try await world { mail, anna in await mail.add(anna, subject: "möte") }
        let model = search(world)
        model.query = "möte"
        await model.submit()
        #expect(model.showsFilterRow)
        model.chip = .people
        #expect(!model.showsFilterRow)
        model.chip = .files
        #expect(!model.showsFilterRow)
        model.chip = .mail
        #expect(model.showsFilterRow)
    }

    @Test func aSecondSubmitWhileAskingAsksOnce() async throws {
        let (world, _) = try await world()
        let model = search(world)
        model.query = "budget"
        model.olderThanSixMonths = true
        async let first: Void = model.submit()
        async let second: Void = model.submit()
        _ = await (first, second)
        await model.settled()
        #expect(await searches(world).filter { $0.params["server"] == "yes" }.count == 1)
        #expect(!model.isAskingServers)
    }

    /// What the servers' search brought in goes again when search closes (main's
    /// `removeBroughtIn`), so it does not linger in folder lists.
    @Test func broughtInMailGoesWhenSearchCloses() async throws {
        let (world, _) = try await world { mail, anna in
            await mail.add(anna, subject: "Gammal kallelse", date: Date(timeIntervalSince1970: 1_500_000_000), onServer: true)
        }
        let model = search(world)
        model.query = "gammal"
        await model.submit()
        let found = try #require(model.results.compactMap(\.message).first)
        #expect(found.subject == "Gammal kallelse")
        model.close()
        await model.settled()
        #expect(await world.mail.messages.allSatisfy { $0.id != found.id })
        #expect(await world.commands("mail.forget_found").map { $0.params["ids"] } == [found.id])
    }

    @Test func broughtInMailThatWasOpenedStaysWhenSearchCloses() async throws {
        let (world, _) = try await world { mail, anna in
            for index in 0..<2 {
                await mail.add(
                    anna, subject: "Gammal kallelse \(index)", date: Date(timeIntervalSince1970: 1_500_000_000 + Double(index)),
                    onServer: true)
            }
        }
        let model = search(world)
        model.query = "gammal"
        await model.submit()
        let found = model.results.compactMap(\.message)
        try #require(found.count == 2)
        model.opened(found[0].id)
        model.close()
        await model.settled()
        let held = await world.mail.messages.map(\.id)
        #expect(held.contains(found[0].id), "opened from search: the message view shows it")
        #expect(!held.contains(found[1].id))
    }

    /// An answer that comes after search closed is let go at once.
    @Test func broughtInMailAnsweredAfterCloseGoesAtOnce() async throws {
        let (world, _) = try await world { mail, anna in
            await mail.add(anna, subject: "Sent svar", date: Date(timeIntervalSince1970: 1_500_000_000), onServer: true)
            // The servers' search, not the local one the query starts beside it.
            await mail.hold("mail.search") { $0.params["server"] == "yes" }
        }
        let model = search(world)
        model.query = "sent"
        async let submitted: Void = model.submit()
        // Closed while the engine is answering: once it has the search, never after a guessed time.
        try await world.mail.whenHeld("mail.search")
        model.close()
        await world.mail.release("mail.search")
        await submitted
        await model.settled()
        #expect(await world.mail.messages.isEmpty)
        #expect(await world.commands("mail.forget_found").count == 1)
    }

    @Test func nothingIsAskedAfterClose() async throws {
        let (world, _) = try await world()
        let model = search(world)
        _ = model.choose(bo)
        model.direction = .to
        model.close()
        await model.settled()
        #expect(await searches(world).filter { $0.params["server"] == "yes" }.count <= 1)
    }

    // MARK: - Support

    /// Events of the account's calendar on the engine, a day apart from tomorrow.
    private func addEvents(_ mail: FakeMailEngine, _ account: String, _ titles: [String]) async {
        let now = Self.now
        await mail.changeCalendar { calendar in
            let work = calendar.addCalendar("Work", account: account)
            for (index, title) in titles.enumerated() {
                calendar.addEvent(title, calendar: work, start: now.addingTimeInterval(Double(index + 1) * 86_400))
            }
        }
    }

    private enum Kind: Equatable { case person, event, file, message, suggestion }

    private func kinds(_ results: [SearchResult]) -> [Kind] {
        results.map { result in
            switch result {
            case .person: .person
            case .event: .event
            case .file: .file
            case .message: .message
            case .suggestion: .suggestion
            }
        }
    }
}
