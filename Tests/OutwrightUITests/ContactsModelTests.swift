// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The engine with two accounts: Anna's books "Work" and "Friends", Home's "Family".
@MainActor
struct ContactsWorld {
    let world: MailWorld
    let anna: String
    let home: String
    /// Work, Friends, Family.
    let books: [String]

    var app: AppModel { world.app }
    var mail: FakeMailEngine { world.mail }

    static func make(
        books names: [(String, Bool)] = [("Work", false), ("Friends", false)],
        home homeBooks: [(String, Bool)] = [("Family", false)], graph: Bool = false,
        phone: (any PhoneContacts)? = nil, records: PhoneExportRecords = PhoneExportRecords()
    ) async throws -> ContactsWorld {
        var anna = ""
        var home = ""
        var books: [String] = []
        let world = try await MailWorld.make(phone: phone.map { PhoneExport(phone: $0, records: records) }) { mail in
            anna = await mail.addAccount("anna@example.org")
            home = await mail.addAccount("home@example.org")
            let (annaID, homeID) = (anna, home)
            books = await mail.changeContacts { contacts in
                names.map { contacts.addBook($0.0, account: annaID, readOnly: $0.1, graph: graph) }
                    + homeBooks.map { contacts.addBook($0.0, account: homeID, readOnly: $0.1) }
            }
        }
        return ContactsWorld(world: world, anna: anna, home: home, books: books)
    }

    @discardableResult
    func add(
        _ name: String, family: String = "", in book: String, email: String? = nil, photo: Data? = nil
    ) async -> String {
        let fields = ContactFields(
            givenName: name, familyName: family,
            emails: [ContactEntry(label: "work", value: email ?? "\(name.lowercased())@example.org")])
        return await mail.changeContacts { $0.add(fields, in: book, photo: photo) }
    }
}

@MainActor @Suite struct ContactsModelTests {
    private func loaded(_ contacts: ContactsWorld) async -> ContactsModel {
        let model = ContactsModel(app: contacts.app)
        model.reload()
        await model.settled()
        return model
    }

    private func names(_ model: ContactsModel) -> [String] {
        model.sections.flatMap(\.contacts).map(\.name)
    }

    /// The list is the engine's: every contact of every book in letter sections, read again when
    /// the engine says the contacts changed.
    @Test func testContactsList() async throws {
        let contacts = try await ContactsWorld.make()
        await contacts.add("Anna", family: "Lind", in: contacts.books[0])
        let model = ContactsModel(app: contacts.app)
        let watching = Task { await model.observe() }
        defer { watching.cancel() }
        try await waitUntil { names(model) == ["Anna Lind"] }
        #expect(names(model) == ["Anna Lind"])
        #expect(model.sections.map(\.letter) == ["L"])

        let bo = await contacts.add("Bo", family: "Berg", in: contacts.books[2])
        await contacts.world.broadcastContacts(contacts.home, added: [bo])
        try await waitUntil { names(model).count == 2 }
        #expect(names(model) == ["Bo Berg", "Anna Lind"])
    }

    @Test func sectionsFollowSwedishAlphabet() async throws {
        let contacts = try await ContactsWorld.make()
        for name in ["Örjan", "Zorro", "Åsa", "Äke", "Adam", "Émile", "Bo", "42"] {
            await contacts.add(name, in: contacts.books[0])
        }
        let model = await loaded(contacts)
        #expect(model.sections.map(\.letter) == ["A", "B", "E", "Z", "Å", "Ä", "Ö", "#"])
        #expect(model.sections.first { $0.letter == "E" }?.contacts.count == 1)
    }

    /// A search keystroke, and clearing the search, sort only names not sorted before: the whole
    /// book is not run through the collation again.
    @Test func testContactSectionsComputedOnce() async throws {
        let contacts = try await ContactsWorld.make()
        for index in 0..<60 { await contacts.add("Name\(index)", in: contacts.books[0]) }
        final class Count { var value = 0 }
        let count = Count()
        let collation = ContactCollation(titles: ContactsModel.alphabet) { contact in
            count.value += 1
            return ContactsModel.letter(of: contact)
        }
        let model = ContactsModel(app: contacts.app, collation: collation)
        model.reload()
        await model.settled()
        #expect(names(model).count == 60)
        let first = count.value
        model.searchText = "name1"
        await model.settled()
        model.searchText = ""
        await model.settled()
        #expect(names(model).count == 60)
        #expect(count.value == first)
        #expect(model.contact(names(model).isEmpty ? "" : model.sections[0].contacts[0].id) != nil)
    }

    /// Typing a search reads the contacts again, not the address books; anything else still does.
    @Test func typingASearchDoesNotReadTheAddressBooksAgain() async throws {
        let contacts = try await ContactsWorld.make()
        for name in ["Bo", "Erik", "Zorro"] { await contacts.add(name, in: contacts.books[0]) }
        let model = await loaded(contacts)
        let before = await contacts.world.commands("contacts.books").count
        for text in ["b", "bo", "b", ""] {
            model.searchText = text
            await model.settled()
        }
        #expect(await contacts.world.commands("contacts.books").count == before)
        #expect(names(model).count == 3)
        model.reload()
        await model.settled()
        #expect(await contacts.world.commands("contacts.books").count == before + 1)
    }

    @Test func indexShowsOnlyLettersInUse() async throws {
        let contacts = try await ContactsWorld.make()
        for name in ["Bo", "Erik", "Zorro"] { await contacts.add(name, in: contacts.books[0]) }
        let model = await loaded(contacts)
        #expect(model.indexLetters(height: 1_000).map(\.title) == ["B", "E", "Z"])
        model.searchText = "bo"
        await model.settled()
        #expect(model.indexLetters(height: 1_000).isEmpty, "no index while searching")
    }

    @Test func indexThinsWhenShort() {
        let letters = (UInt8(ascii: "A")...UInt8(ascii: "Z")).map { String(UnicodeScalar($0)) }
        let entries = ContactsModel.thinned(letters, height: 120)
        #expect(entries.contains { $0.title == "•" })
        #expect(CGFloat(entries.count) * 14 <= 120, "every entry has its 14 points")
        #expect(entries.first?.title == "A" && entries.last?.title == "Z")
        #expect(entries.allSatisfy { letters.contains($0.letter) }, "a dot jumps to a letter it stands for")
        #expect(ContactsModel.thinned(letters, height: 26 * 14).map(\.title) == letters, "room for all: all")
    }

    @Test func aDeletedContactLeavesTheStack() async throws {
        let contacts = try await ContactsWorld.make()
        await contacts.add("Bo", in: contacts.books[0])
        await contacts.add("Eva", in: contacts.books[0])
        let model = await loaded(contacts)
        let ids = model.sections.flatMap(\.contacts).map(\.id)
        model.path = ids
        await contacts.mail.changeContacts { $0.remove(ids[1]) }
        model.reload()
        await model.settled()
        #expect(model.path == [ids[0]])
    }

    @Test func aCardHiddenBySearchStays() async throws {
        let contacts = try await ContactsWorld.make()
        let bo = await contacts.add("Bo", in: contacts.books[0])
        await contacts.add("Eva", in: contacts.books[0])
        let model = await loaded(contacts)
        model.path = [bo]
        model.searchText = "eva"
        await model.settled()
        #expect(model.path == [bo], "Bo is still a contact")
    }

    @Test func aBookTurningWritableEnablesAddWhileWatching() async throws {
        let contacts = try await ContactsWorld.make(books: [("Own", true)], home: [])
        let model = ContactsModel(app: contacts.app)
        let watching = Task { await model.observe() }
        defer { watching.cancel() }
        try await waitUntil { !model.bookGroups.isEmpty }
        #expect(model.addState == .readOnly)
        let anna = contacts.anna
        await contacts.mail.changeContacts { $0.setBooks([AddressBookRow(id: "b1", account: anna, name: "Own")]) }
        await contacts.world.broadcastContacts(contacts.anna)
        try await waitUntil { model.canAdd }
        #expect(model.canAdd)
    }

    @Test func emptyStateOffersAddAccountOnlyWithoutContacts() async throws {
        let contacts = try await ContactsWorld.make(books: [], home: [])
        let model = await loaded(contacts)
        #expect(model.addState == .noBook, "no account has contacts: Add account")
        let anna = contacts.anna
        await contacts.mail.changeContacts {
            $0.setBooks([AddressBookRow(id: "b1", account: anna, name: "Shared", readOnly: true)])
        }
        model.reload()
        await model.settled()
        #expect(model.addState == .readOnly, "contacts, but none can be added: no Add account")
        await contacts.mail.changeContacts { $0.setBooks([AddressBookRow(id: "b1", account: anna, name: "Own")]) }
        model.reload()
        await model.settled()
        #expect(model.addState == .canAdd)
    }

    @Test func filterShowsOnlyChosenBooks() async throws {
        let contacts = try await ContactsWorld.make()
        await contacts.add("Anna", in: contacts.books[0])
        await contacts.add("Bo", in: contacts.books[1])
        await contacts.add("Cia", in: contacts.books[2])
        let model = await loaded(contacts)
        #expect(model.sections.flatMap(\.contacts).count == 3)
        model.shownBooks = [contacts.books[1], contacts.books[2]]
        await model.settled()
        #expect(Set(model.sections.flatMap(\.contacts).map(\.details.givenName)) == ["Bo", "Cia"])
        model.shownBooks = []
        await model.settled()
        #expect(model.sections.isEmpty, "no book chosen shows none")
        model.shownBooks = nil
        await model.settled()
        #expect(model.sections.flatMap(\.contacts).count == 3)
    }

    @Test func searchNarrowsTheList() async throws {
        let contacts = try await ContactsWorld.make()
        await contacts.add("Anna", family: "Lind", in: contacts.books[0])
        await contacts.add("Bo", family: "Berg", in: contacts.books[0])
        let model = await loaded(contacts)
        model.searchText = "lind"
        await model.settled()
        #expect(model.sections.flatMap(\.contacts).map(\.details.givenName) == ["Anna"])
        model.searchText = ""
        await model.settled()
        #expect(model.sections.flatMap(\.contacts).count == 2)
    }

    @Test func groupsListBooksUnderTheirAccount() async throws {
        let contacts = try await ContactsWorld.make()
        let model = await loaded(contacts)
        #expect(model.bookGroups.count == 2)
        #expect(model.bookGroups[0].account.address == "anna@example.org")
        #expect(model.bookGroups[0].books.map(\.id) == [contacts.books[0], contacts.books[1]])
        #expect(model.bookGroups[1].books.map(\.id) == [contacts.books[2]])
    }

    @Test func anEngineThatCantBeReadShowsTheFailure() async throws {
        let contacts = try await ContactsWorld.make()
        await contacts.mail.changeContacts { $0.failing["contacts.list"] = "server_failed" }
        let model = await loaded(contacts)
        #expect(model.failed)
        await contacts.mail.changeContacts { $0.failing = [:] }
        model.reload()
        await model.settled()
        #expect(!model.failed)
    }

    /// Past the pictures an app holds, the ones read longest ago make room: those read lately (a
    /// list scrolled back) are not read from the engine again.
    @Test func recentPhotosStayWhenTheHeldOnesAreFull() async throws {
        let contacts = try await ContactsWorld.make()
        let png = try #require(testPNG(width: 4, height: 4))
        var ids: [String] = []
        for index in 0..<600 { ids.append(await contacts.add("P\(index)", in: contacts.books[0], photo: png)) }
        for id in ids { _ = await ContactPhotos.photo(id, app: contacts.app) }
        let before = await contacts.world.commands("contacts.photo").count
        for id in ids[450...] { _ = await ContactPhotos.photo(id, app: contacts.app) }
        #expect(await contacts.world.commands("contacts.photo").count == before)
    }

    /// A picture comes from the engine for the contact it is of, and is read again once the
    /// contact changed.
    @Test func testPhotoLoads() async throws {
        let contacts = try await ContactsWorld.make()
        let first = try #require(testPNG(width: 4, height: 4))
        let maja = await contacts.add("Maja", in: contacts.books[0], photo: first)
        #expect(await ContactPhotos.photo(maja, app: contacts.app) == first)
        let second = try #require(testPNG(width: 8, height: 8))
        await contacts.mail.changeContacts { $0.change(maja) { $0.photo = second } }
        #expect(await ContactPhotos.photo(maja, app: contacts.app) == first, "held until the contact changes")
        await contacts.world.broadcastContacts(contacts.anna, changed: [maja])
        try await waitUntil { contacts.app.contactStamp(maja) > 0 }
        #expect(await ContactPhotos.photo(maja, app: contacts.app) == second)
        let card = PersonCardModel(app: contacts.app, request: PersonRequest(contact: maja))
        let watching = Task { await card.observe() }
        defer { watching.cancel() }
        try await waitUntil { card.photo != nil }
        #expect(card.photo == second)
        #expect(await contacts.mail.changeContacts { $0.fetchedPhotos } == [maja], "the card asks a server keeping photos apart")
    }
}

/// The contact shown beside the list on a wide phone, as the list changes under it.
@MainActor @Suite struct ContactsSelectionTests {
    /// Anna, Bo and Cecilia in one book.
    private func fixture() async throws -> (model: ContactsModel, contacts: ContactsWorld, ids: [String]) {
        let contacts = try await ContactsWorld.make()
        var ids: [String] = []
        for name in ["Anna", "Bo", "Cecilia"] { ids.append(await contacts.add(name, in: contacts.books[0])) }
        let model = ContactsModel(app: contacts.app)
        model.reload()
        await model.settled()
        return (model, contacts, ids)
    }

    @Test func removingTheSelectedContactSelectsTheNext() async throws {
        let (model, contacts, ids) = try await fixture()
        model.selected = ids[1]
        await contacts.mail.changeContacts { $0.remove(ids[1]) }
        model.reload()
        await model.settled()
        #expect(model.selected == ids[2])
    }

    @Test func searchThatHidesTheSelectionMovesIt() async throws {
        let (model, _, ids) = try await fixture()
        model.selected = ids[0]
        model.searchText = "Cecilia"
        await model.settled()
        #expect(model.selected == ids[2])
    }
}
