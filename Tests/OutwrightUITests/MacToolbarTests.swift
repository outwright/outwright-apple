// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

private func row(_ id: String, folder: String = "inbox", account: String = "a1", unread: Bool = false) -> MailRow {
    MailRow(
        id: id, thread: "t-\(id)", account: account, folder: folder,
        date: Date(timeIntervalSince1970: 1_800_000_000), from: MailAddress(email: "bo@example.org"), unread: unread)
}

/// The Mac window's toolbar: which items each section shows, and which are enabled.
@Suite struct MacToolbarTests {
    @Test func mailToolbarEnablesWhatMailActionsAllows() {
        let answers: Set<MacToolbarItem> = [.reply, .replyAll, .forward]
        let changes: Set<MacToolbarItem> = [.delete, .archive, .move, .flag, .markRead]
        let always: Set<MacToolbarItem> = [.newMessage, .sync]
        let cases: [(name: String, selection: MailSelection, enabled: Set<MacToolbarItem>)] = [
            ("nothing", .none, always),
            ("a message", MailSelection(conversation: [row("m1")]), always.union(answers).union(changes)),
            ("a draft", MailSelection(conversation: [row("m2", folder: "drafts")], draftFolders: ["drafts"]),
                always.union(changes)),
            ("several", MailSelection(rows: [row("m3"), row("m4")]), always.union(changes)),
            ("several of two accounts", MailSelection(rows: [row("m5"), row("m6", account: "a2")]),
                always.union(changes).subtracting([.move])),
        ]
        for (name, selection, enabled) in cases {
            let toolbar = MacToolbarItems(section: .mail, actions: MailActions(selection: selection))
            let shown = Set(toolbar.items.filter(toolbar.isEnabled))
            #expect(shown == enabled, "\(name)")
        }
        // No list in view (the window still opening): only what needs no selection.
        let none = MacToolbarItems(section: .mail, actions: nil)
        #expect(Set(none.items.filter(none.isEnabled)) == always)
    }

    @Test func calendarToolbarHasNoMailItems() {
        let mail: Set<MacToolbarItem> = [
            .newMessage, .reply, .replyAll, .forward, .delete, .archive, .move, .flag, .markRead, .sync,
        ]
        let calendar = MacToolbarItems(section: .calendar, actions: MailActions(selection: .none))
        #expect(Set(calendar.items).isDisjoint(with: mail))
        #expect(calendar.items.allSatisfy(calendar.isEnabled))
        let contacts = MacToolbarItems(section: .contacts, actions: nil)
        #expect(Set(contacts.items).isDisjoint(with: mail))
    }
}

/// The window's search field: it searches the section in view.
@MainActor @Suite struct MacSearchTests {
    private func world() async throws -> MailWorld {
        try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            await mail.add(account, subject: "Lunch on Friday")
        }
    }

    @Test func searchTextIsClearedWhenTheSectionChanges() async throws {
        let world = try await world()
        let contacts = ContactsModel(app: world.app)
        let search = MacSearch(app: world.app, contacts: contacts)
        search.text = "lunch"
        #expect(world.app.isSearching)
        search.sectionChanged(to: .contacts)
        #expect(search.text.isEmpty)
        #expect(!world.app.isSearching)
        // In Contacts the field narrows the contact list.
        search.text = "bo"
        #expect(contacts.searchText == "bo")
        #expect(!world.app.isSearching)
        search.sectionChanged(to: .mail)
        #expect(contacts.searchText.isEmpty)
        #expect(search.text.isEmpty)
    }

    @Test func anEmptyQueryShowsTheFolderNotAnEmptyResult() async throws {
        let world = try await world()
        let search = MacSearch(app: world.app, contacts: ContactsModel(app: world.app))
        search.text = "   "
        #expect(!world.app.isSearching)
        #expect(!search.showsResults)
        search.text = "lunch"
        #expect(world.app.isSearching)
        #expect(world.app.search?.query == "lunch")
        #expect(search.showsResults)
        // Escape, or the field cleared: the folder again, and search closed.
        search.text = ""
        #expect(!world.app.isSearching)
        #expect(world.app.search == nil)
        #expect(!search.showsResults)
    }

    @Test func searchClosedElsewhereShowsTheFolderAndEmptiesTheField() async throws {
        let world = try await world()
        let search = MacSearch(app: world.app, contacts: ContactsModel(app: world.app))
        let inbox = try #require(world.app.engineFolders.first { $0.kind == .inbox })
        // A folder chosen in the sidebar, a message opened from elsewhere, an account shown: each
        // closes search in the columns, and the window shows the folder again.
        let closings: [(String, () -> Void)] = [
            ("folder", { world.app.open(inbox.id) }),
            ("message", { world.app.messageToOpen = "m-elsewhere" }),
            ("account", { world.app.showAccount(nil) }),
        ]
        for (name, close) in closings {
            search.text = "lunch"
            #expect(search.showsResults, "\(name)")
            close()
            #expect(!world.app.isSearching, "\(name)")
            #expect(!search.showsResults, "\(name)")
            try await world.until { search.text.isEmpty }
            #expect(search.text.isEmpty, "\(name)")
            world.app.messageToOpen = nil
        }
    }

    @Test func aPersonChosenAmongTheResultsTakesTheFieldsPlace() async throws {
        let world = try await world()
        let search = MacSearch(app: world.app, contacts: ContactsModel(app: world.app))
        search.text = "anna"
        let model = try #require(world.app.search)
        // A person chosen in the results, as their row does: their mail, the words typed gone.
        let anna = SearchPerson(name: "Anna", emails: ["anna@example.org"], detail: "", contact: nil)
        #expect(model.choose(anna))
        model.query = ""
        try await world.until { search.text.isEmpty }
        #expect(search.text.isEmpty)
        #expect(search.showsResults)
        #expect(world.app.isSearching)
        // What is typed next narrows the person's mail.
        search.text = "lunch"
        #expect(model.query == "lunch")
        #expect(model.token == anna)
        // The person taken away with nothing typed: the folder again.
        search.text = ""
        #expect(search.showsResults)
        model.removeToken()
        try await world.until { !world.app.isSearching }
        #expect(!search.showsResults)
        // Escape leaves a person's mail too.
        search.text = "anna"
        let again = try #require(world.app.search)
        #expect(again.choose(anna))
        again.query = ""
        try await world.until { search.text.isEmpty }
        search.leave()
        #expect(!world.app.isSearching)
        #expect(!search.showsResults)
    }

    @Test func theCalendarsSearchLooksForEventsOnly() async throws {
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            await mail.add(account, subject: "Dentist on Monday")
            await mail.changeCalendar { calendar in
                let home = calendar.addCalendar("Home", account: account)
                calendar.addEvent("Dentist", calendar: home, start: Date().addingTimeInterval(86_400))
            }
        }
        let search = MacSearch(app: world.app, contacts: ContactsModel(app: world.app))
        search.sectionChanged(to: .calendar)
        search.text = "dentist"
        let model = try #require(world.app.search)
        await model.settled()
        // Events only: the calendar shows no message to open, and offers no other kind to choose.
        #expect(!model.results.isEmpty)
        #expect(model.results.allSatisfy { if case .event = $0 { true } else { false } })
        #expect(!search.offersKinds)
        // Mail's search offers every kind.
        search.sectionChanged(to: .mail)
        search.text = "dentist"
        #expect(search.offersKinds)
    }
}
#endif
