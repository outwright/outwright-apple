// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// The end of the list: the engine's next page, then older mail from the servers on demand.
@MainActor @Suite struct InboxPagingTests {
    private func count(_ model: InboxModel) -> Int {
        model.sections.reduce(0) { $0 + $1.rows.count }
    }

    private func inbox(_ world: MailWorld, _ scope: MailScope = .allAccounts) async throws -> InboxModel {
        let defaults = try #require(UserDefaults(suiteName: "paging-\(UUID().uuidString)"))
        let model = InboxModel(app: world.app, scope: scope, defaults: defaults)
        await model.settled()
        return model
    }

    @Test func theEndOfTheListShowsMoreOfWhatIsHeldBeforeAskingTheServer() async throws {
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page + 50) { await mail.add(anna) }
        }
        let model = try await inbox(world)
        #expect(count(model) == InboxModel.page)
        await model.loadMore()
        #expect(count(model) == InboxModel.page + 50)
        #expect(await world.commands("mail.fetch_older").isEmpty, "what the engine holds comes first")
    }

    @Test func testOlderMailOnDemand() async throws {
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            await mail.add(anna, date: Date(timeIntervalSince1970: 1_800_000_000))
            await mail.add(anna, date: Date(timeIntervalSince1970: 1_700_000_000), onServer: true)
            await mail.add(anna, date: Date(timeIntervalSince1970: 1_600_000_000), onServer: true)
        }
        let model = try await inbox(world)
        #expect(count(model) == 1)
        #expect(await world.commands("mail.fetch_older").isEmpty, "nothing is fetched until the end is reached")
        await model.loadMore()
        #expect(count(model) == 2)
        #expect(await world.commands("mail.fetch_older").map { $0.params["folder"] } == [nil])
        await model.loadMore()
        #expect(count(model) == 3)
        await model.loadMore()
        #expect(await world.commands("mail.fetch_older").count == 2, "the servers said nothing older is left")
        #expect(!model.isLoadingOlder)
    }

    @Test func anotherListStartsOverAtOnePage() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in anna = await mail.addAccount("anna@example.org") }
        let model = try await inbox(world)
        await model.loadMore()
        await model.loadMore()
        #expect(await world.commands("mail.fetch_older").count == 1)
        model.scope = .folder(await world.mail.folder(anna, .sent))
        await model.settled()
        await model.loadMore()
        #expect(await world.commands("mail.fetch_older").count == 2, "a new list may have older mail again")
        #expect(await world.commands("mail.fetch_older").last?.params["folder"] == world.mail.folder(anna, .sent))
    }

    @Test func aFailedFetchIsNotAskedAgainUntilTheEndIsReachedAgain() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        await world.mail.fail("mail.fetch_older")
        let model = try await inbox(world)
        await model.loadMore()
        #expect(await world.commands("mail.fetch_older").count == 1)
        #expect(model.limit == InboxModel.page, "no page more, so the end of the list does not ask again by itself")
        await model.loadMore()
        #expect(await world.commands("mail.fetch_older").count == 2, "reached again, the end asks again")
    }

    /// Older mail that adds nothing to the list (it all belongs to a conversation already shown)
    /// adds no page either, so the end of the list, still in view, does not ask the servers over
    /// and over; reached again, it asks again.
    @Test func testOlderMailStopsWhenNothingAdded() async throws {
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            await mail.add(anna, thread: "t", date: Date(timeIntervalSince1970: 1_800_000_000))
            for day in 1...3 {
                await mail.add(anna, thread: "t", date: Date(timeIntervalSince1970: 1_800_000_000 - Double(day) * 86_400),
                               onServer: true)
            }
        }
        let model = try await inbox(world)
        #expect(count(model) == 1)
        await model.loadMore()
        #expect(await world.commands("mail.fetch_older").count == 1)
        #expect(count(model) == 1)
        #expect(model.limit == InboxModel.page, "nothing came, so the end of the list does not ask again by itself")
    }
    // MARK: A bounded window of pages

    /// Far down a long list the list holds the pages around what is shown, never every page read, so
    /// what is drawn never grows with how far the owner scrolled; back up, the pages above are read
    /// again by their cursors, the window still bounded, until the top shows the first page.
    @Test func aLongScrollHoldsABoundedWindowAndReadsTheTopAgain() async throws {
        var added: [String] = []
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page * 10) { added.append(await mail.add(anna)) }
        }
        let newestFirst = Array(added.reversed())
        let bound = InboxModel.page * InboxModel.pagesHeld
        let model = try await inbox(world)
        for _ in 0..<9 {
            await model.loadMore()
            #expect(count(model) <= bound)
        }
        #expect(model.hasMoreAbove)
        #expect(model.sections.last?.rows.last?.id == newestFirst.last, "the end of the list is shown")
        var reads = 0
        while model.hasMoreAbove, reads < 20 {
            await model.loadAbove()
            #expect(count(model) <= bound)
            reads += 1
        }
        #expect(!model.hasMoreAbove)
        let shown = model.sections.flatMap(\.rows).map(\.id)
        #expect(Array(shown.prefix(InboxModel.page)) == Array(newestFirst.prefix(InboxModel.page)))
        #expect(Set(shown).count == shown.count, "no row twice")
        // Down again from the top: the page below is read by cursor again, the rows still in order
        // with none left out.
        await model.loadMore()
        let again = model.sections.flatMap(\.rows).map(\.id)
        let start = try #require(again.first.flatMap { newestFirst.firstIndex(of: $0) })
        #expect(again == Array(newestFirst[start..<(start + again.count)]))
        #expect(again.last == newestFirst[InboxModel.page * (InboxModel.pagesHeld + 1) - 1])
    }

    /// New mail while the window is far down is not put in the middle of the list: it comes with the
    /// first page when the top is shown again.
    @Test func newMailWhileFarDownComesWithTheTop() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page * 5) { await mail.add(anna) }
        }
        let model = try await inbox(world)
        for _ in 0..<4 { await model.loadMore() }
        #expect(model.hasMoreAbove)
        let fresh = await world.mail.add(anna, date: Date(timeIntervalSince1970: 1_900_000_000))
        let inbox = await world.mail.folder(anna, .inbox)
        await world.broadcast(MailBroadcast(account: anna, folder: inbox, added: [fresh], threads: ["t" + fresh.dropFirst()]))
        await model.settled()
        #expect(!model.sections.flatMap(\.rows).contains { $0.id == fresh })
        while model.hasMoreAbove { await model.loadAbove() }
        #expect(model.sections.first?.rows.first?.id == fresh)
    }

    // MARK: Reloads keep the window whole and in place

    private func shown(_ model: InboxModel) -> [String] {
        model.sections.flatMap(\.rows).map(\.id)
    }

    /// The rows shown are one run of the list as the engine has it, newest first: none left out
    /// between two, none twice.
    private func isRun(_ rows: [String], of newestFirst: [String]) -> Bool {
        guard let first = rows.first, let start = newestFirst.firstIndex(of: first),
            start + rows.count <= newestFirst.count
        else { return rows.isEmpty }
        return Array(newestFirst[start..<(start + rows.count)]) == rows
    }

    /// New mail while another list is shown makes the first page end earlier: shown again, the pages
    /// held below it start where it ends now, so scrolled down past them and back up no row is lost.
    @Test func aReloadKeepsThePagesHeldContiguous() async throws {
        var anna = ""
        var added: [String] = []
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page * 6) { added.append(await mail.add(anna)) }
        }
        let model = try await inbox(world)
        await model.loadMore()
        await model.loadMore()
        model.scope = .folder(await world.mail.folder(anna, .sent))
        await model.settled()
        for _ in 0..<5 { added.append(await world.mail.add(anna)) }
        model.scope = .allAccounts
        await model.settled()
        let newestFirst = Array(added.reversed())
        #expect(isRun(shown(model), of: newestFirst))
        await model.loadMore()
        await model.loadMore()
        #expect(model.hasMoreAbove)
        while model.hasMoreAbove { await model.loadAbove() }
        #expect(isRun(shown(model), of: newestFirst), "no row lost between two pages")
        #expect(shown(model).first == newestFirst.first)
    }

    /// A kept list shown again is brought in step below its first page too: a thread gone meanwhile
    /// leaves no ghost, and one that came older than the first page shows.
    @Test func aKeptListShownAgainIsInStepBelowItsFirstPage() async throws {
        var anna = ""
        var added: [String] = []
        var cameLater = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page * 2 + 100) { added.append(await mail.add(anna)) }
            // Older than the first page, in Other until it is moved to Focused.
            cameLater = await mail.add(anna, date: Date(timeIntervalSince1970: 1_800_000_000 + 150.5 * 60), focus: .other)
        }
        let model = try await inbox(world)
        await model.loadMore()
        let gone = added[150]
        #expect(shown(model).contains(gone))
        model.scope = .folder(await world.mail.folder(anna, .sent))
        await model.settled()
        // Changed while the Inbox is not shown: the list in view hears nothing of it.
        await world.mail.remove(gone)
        await world.mail.setFocus(cameLater, .focused)
        model.scope = .allAccounts
        await model.settled()
        #expect(!shown(model).contains(gone), "no ghost")
        #expect(shown(model).contains(cameLater), "what came in shows")
    }

    /// A reload while scrolled far down (a resume, a broadcast without threads) keeps the owner's
    /// place: the same rows, the pages above still let go of, the open conversation still open.
    @Test func aReloadFarDownKeepsTheOwnersPlace() async throws {
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page * 6) { await mail.add(anna) }
        }
        let model = try await inbox(world)
        for _ in 0..<4 { await model.loadMore() }
        #expect(model.hasMoreAbove)
        let before = shown(model)
        let open = try #require(before.dropFirst(250).first)
        model.selected = open
        model.engineStarted()
        await model.settled()
        #expect(model.hasMoreAbove)
        #expect(shown(model) == before)
        #expect(model.selected == open)
    }

    #if os(macOS)
    /// On the Mac a reload far down keeps the conversation open, and a row chosen and scrolled away
    /// stays chosen.
    @Test func aReloadFarDownKeepsTheMacsChoice() async throws {
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page * 6) { await mail.add(anna) }
        }
        let model = try await inbox(world)
        for _ in 0..<3 { await model.loadMore() }
        let selection = MacMailSelection()
        selection.rowsChanged(model.sections.flatMap(\.rows), scrolledAway: model.scrolledAway)
        let open = try #require(shown(model).dropFirst(450).first)
        selection.rows = [open]
        model.reload()
        await model.settled()
        selection.rowsChanged(model.sections.flatMap(\.rows), scrolledAway: model.scrolledAway)
        #expect(selection.conversation == open)
    }
    #endif

    /// A page read at the end that a reload overtakes is not put after what the reload read: it is
    /// read again from where the list ends now, so the rows stay one run.
    @Test func aLoadMoreOvertakenByAReloadIsReadAgain() async throws {
        var added: [String] = []
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page * 6) { added.append(await mail.add(anna)) }
        }
        let newestFirst = Array(added.reversed())
        let model = try await inbox(world)
        for _ in 0..<3 { await model.loadMore() }
        #expect(model.hasMoreAbove)
        await world.mail.hold("mail.list") { $0.cursor != nil }
        let more = Task { await model.loadMore() }
        try await world.mail.whenHeld("mail.list")
        model.reload()
        await model.settled()
        await world.mail.release("mail.list")
        await more.value
        await model.settled()
        #expect(isRun(shown(model), of: newestFirst))
        #expect(shown(model).last == newestFirst[InboxModel.page * 5 - 1], "the page read again after the reload")
        #expect(count(model) <= InboxModel.page * InboxModel.pagesHeld)
    }

    /// The end of the list staying in view as the list grows (no scroll of the owner's) reads on by
    /// itself only while the list holds less than a page: it never pages itself down, letting go of
    /// the newest mail at its top.
    @Test func theEndStayingInViewNeverPagesTheListDown() async throws {
        var added: [String] = []
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page * 5) { added.append(await mail.add(anna)) }
        }
        let newestFirst = Array(added.reversed())
        let model = try await inbox(world)
        await model.loadMore()
        for _ in 0..<(InboxModel.pagesHeld * 2) { await model.loadMoreInView() }
        #expect(!model.hasMoreAbove, "no page let go of above")
        #expect(shown(model).first == newestFirst.first, "the newest mail is still shown")
    }

    /// A list shorter than a page, its end still in view, reads on by itself while it grows: older
    /// mail from the servers fills it.
    @Test func aShortListInViewReadsOnWhileItGrows() async throws {
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            await mail.add(anna, date: Date(timeIntervalSince1970: 1_800_000_000))
            await mail.add(anna, date: Date(timeIntervalSince1970: 1_700_000_000), onServer: true)
            await mail.add(anna, date: Date(timeIntervalSince1970: 1_600_000_000), onServer: true)
        }
        let model = try await inbox(world)
        await model.loadMore()
        #expect(count(model) == 2)
        await model.loadMoreInView()
        #expect(count(model) == 3)
    }

    /// The end of the list lets go of a page above while the nearest page above is read again: the
    /// read is not dropped, it reads again for the pages held now, so the newest rows come back and
    /// the top's spinner does not stay.
    @Test func aReadAboveOvertakenByTheEndsPagingReadsAgain() async throws {
        var added: [String] = []
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page * 5) { added.append(await mail.add(anna)) }
        }
        let newestFirst = Array(added.reversed())
        let model = try await inbox(world)
        for _ in 0..<3 { await model.loadMore() }
        #expect(model.hasMoreAbove)
        let reads = model.aboveReads
        await world.mail.hold("mail.list") { $0.cursor == nil }
        let above = Task { await model.loadAbove() }
        try await world.mail.whenHeld("mail.list")
        await model.loadMore()
        await world.mail.release("mail.list")
        await above.value
        #expect(model.aboveReads != reads, "the top follows what was read")
        #expect(shown(model).first == newestFirst[InboxModel.page], "the page let go of meanwhile came back")
        #expect(isRun(shown(model), of: newestFirst))
        #expect(count(model) <= InboxModel.page * InboxModel.pagesHeld)
    }

    /// Mail that came above while far down is read on until the pages above meet the window, each
    /// page held on its own so the window stays bounded.
    @Test func newMailAboveIsReadUntilItMeetsTheWindow() async throws {
        var anna = ""
        var added: [String] = []
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page * 5) { added.append(await mail.add(anna)) }
        }
        let model = try await inbox(world)
        for _ in 0..<3 { await model.loadMore() }
        #expect(model.hasMoreAbove)
        for _ in 0..<150 { added.append(await world.mail.add(anna)) }
        let newestFirst = Array(added.reversed())
        while model.hasMoreAbove {
            await model.loadAbove()
            #expect(count(model) <= InboxModel.page * InboxModel.pagesHeld)
            #expect(isRun(shown(model), of: newestFirst))
        }
        #expect(shown(model).first == newestFirst.first)
    }

    /// So much mail came above that the pages above cannot meet the window within it: the list
    /// starts again at its top, one run.
    @Test func muchNewMailAboveStartsAgainAtTheTop() async throws {
        var anna = ""
        var added: [String] = []
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page * 5) { added.append(await mail.add(anna)) }
        }
        let model = try await inbox(world)
        for _ in 0..<3 { await model.loadMore() }
        for _ in 0..<(InboxModel.page * 3 + 100) { added.append(await world.mail.add(anna)) }
        let newestFirst = Array(added.reversed())
        while model.hasMoreAbove { await model.loadAbove() }
        #expect(shown(model).first == newestFirst.first)
        #expect(isRun(shown(model), of: newestFirst))
        #expect(count(model) <= InboxModel.page * InboxModel.pagesHeld)
    }

    // MARK: A selection reaches past the window

    /// Rows chosen and then scrolled far away stay chosen, and an action on the selection acts on
    /// every one of them, not only those still held.
    @Test func aSelectionActsOnRowsScrolledAway() async throws {
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page * 5) { await mail.add(anna) }
        }
        let model = try await inbox(world)
        let top = try #require(shown(model).first)
        model.beginSelecting(top)
        for _ in 0..<3 { await model.loadMore() }
        let held = try #require(shown(model).last)
        model.toggleSelection(held)
        #expect(model.scrolledAway.contains(top))
        #expect(model.selection == [top, held], "chosen, though scrolled away")
        model.archiveSelected()
        await model.settled()
        #expect(world.app.pendingMail.hidden.isSuperset(of: [top, held]), "both archived")
    }

    #if os(macOS)
    /// On the Mac an action on the chosen rows reaches those scrolled away too.
    @Test func theMacsCommandsActOnRowsScrolledAway() async throws {
        let world = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
            let anna = await mail.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page * 5) { await mail.add(anna) }
        }
        let model = try await inbox(world)
        let selection = MacMailSelection()
        let commands = MacMailCommands(app: world.app, inbox: model, selection: selection)
        selection.rowsChanged(model.sections.flatMap(\.rows))
        let top = try #require(shown(model).first)
        let next = try #require(shown(model).dropFirst().first)
        selection.rows = [top, next]
        for _ in 0..<3 { await model.loadMore() }
        selection.rowsChanged(model.sections.flatMap(\.rows), scrolledAway: model.scrolledAway)
        #expect(Set(selection.chosenRows.map(\.id)) == [top, next], "the toolbar and menus see both")
        commands.perform(.archive, on: selection.rows)
        await model.settled()
        #expect(world.app.pendingMail.hidden.isSuperset(of: [top, next]), "both archived")
    }
    #endif
}
