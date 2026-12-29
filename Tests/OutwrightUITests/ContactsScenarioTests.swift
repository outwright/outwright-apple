// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The contacts list as the owner uses it: read from the engine into sections, kept current by the
/// engine's broadcasts, searched, filtered by book, the contact shown beside it followed as the
/// list changes, the pictures held, and the add button by what the books allow. Anna's books are
/// "Work" and "Friends", Home's "Family".
@MainActor @Suite struct ContactsScenarioTests {
    private func names(_ model: ContactsModel) -> [String] {
        model.sections.flatMap(\.contacts).map(\.name)
    }

    @Test(.scenario) func theListThroughAnOwnersSession() async throws {
        let contacts = try await ContactsWorld.make()
        defer { contacts.world.close() }
        let model = ContactsModel(app: contacts.app)
        let watching = Task { await model.observe() }
        defer { watching.cancel() }

        try await step("the list is the engine's, in letter sections, and read again when the engine says contacts changed") {
            await contacts.add("Anna", family: "Lind", in: contacts.books[0])
            model.reload()
            try await waitUntil("Anna shown") { names(model) == ["Anna Lind"] }
            #expect(model.sections.map(\.letter) == ["L"])
            let bo = await contacts.add("Bo", family: "Berg", in: contacts.books[2])
            await contacts.world.broadcastContacts(contacts.home, added: [bo])
            try await waitUntil("Bo shown") { names(model).count == 2 }
            #expect(names(model) == ["Bo Berg", "Anna Lind"])
            // A read the engine's notice starts while the search's waits: settled waits for it too.
            contacts.world.engine.hold("contacts.list")
            model.reload()
            try await contacts.world.engine.whenHeld("contacts.list")
            model.searchText = "lind"
            // Runs once settled waits for the search's read: a newer read, then the held one let go.
            Task {
                model.reload()
                contacts.world.engine.release("contacts.list")
            }
            await model.settled()
            #expect(names(model) == ["Anna Lind"], "settled waits for the read a notice started meanwhile")
            model.searchText = ""
            await model.settled()
        }
        try await step("sections follow the Swedish alphabet, with a section for what is no letter") {
            for name in ["Örjan", "Zorro", "Åsa", "Äke", "Adam", "Émile", "Bo", "42"] {
                await contacts.add(name, in: contacts.books[1])
            }
            model.reload()
            await model.settled()
            #expect(model.sections.map(\.letter) == ["A", "B", "E", "L", "Z", "Å", "Ä", "Ö", "#"])
            #expect(model.sections.first { $0.letter == "E" }?.contacts.count == 1)
            #expect(model.sections.first { $0.letter == "B" }?.contacts.count == 2)
        }
        try await step("the first contacts show while the rest of a long list is still read") {
            let first = ContactsModel(app: contacts.app, collation: .phone, firstPage: 2)
            contacts.world.engine.hold("contacts.list") { $0.params["limit"] != "2" }
            defer { contacts.world.engine.release("contacts.list") }
            first.reload()
            try await contacts.world.engine.whenHeld("contacts.list")
            try await waitUntil("the first page shown") { first.sections.flatMap(\.contacts).count == 2 }
            contacts.world.engine.release("contacts.list")
            await first.settled()
            #expect(names(first).count == 10)
        }
        try await step("a second observer while one runs ends at once: the list is followed once, from the app's start") {
            final class Ended { var value = false }
            let ended = Ended()
            let second = Task { @MainActor in
                await model.observe()
                ended.value = true
            }
            defer { second.cancel() }
            try await waitUntil("the second observer ended") { ended.value }
        }
        try await step("a search narrows the list and sorts only what was not sorted before, nor does it read the books") {
            final class Count { var value = 0 }
            let count = Count()
            let collation = ContactCollation(titles: ContactsModel.alphabet) { contact in
                count.value += 1
                return ContactsModel.letter(of: contact)
            }
            let searched = ContactsModel(app: contacts.app, collation: collation)
            searched.reload()
            await searched.settled()
            #expect(names(searched).count == 10)
            let first = count.value
            let reads = await contacts.world.commands("contacts.books").count
            for text in ["lind", "li", "lind", ""] {
                searched.searchText = text
                await searched.settled()
                if text == "lind" { #expect(searched.sections.flatMap(\.contacts).map(\.details.givenName) == ["Anna"]) }
            }
            #expect(names(searched).count == 10 && count.value == first)
            #expect(await contacts.world.commands("contacts.books").count == reads)
            searched.reload()
            await searched.settled()
            #expect(await contacts.world.commands("contacts.books").count == reads + 1)
        }
        try await step("the index shows the letters in use, none while searching, and thins to the room it has") {
            model.shownBooks = [contacts.books[0]]
            await model.settled()
            #expect(model.indexLetters(height: 1_000).map(\.title) == ["L"])
            model.shownBooks = nil
            await model.settled()
            model.searchText = "bo"
            await model.settled()
            #expect(model.indexLetters(height: 1_000).isEmpty, "no index while searching")
            model.searchText = ""
            await model.settled()
            let letters = (UInt8(ascii: "A")...UInt8(ascii: "Z")).map { String(UnicodeScalar($0)) }
            let entries = ContactsModel.thinned(letters, height: 120)
            #expect(entries.contains { $0.title == "•" } && CGFloat(entries.count) * 14 <= 120)
            #expect(entries.first?.title == "A" && entries.last?.title == "Z")
            #expect(entries.allSatisfy { letters.contains($0.letter) }, "a dot jumps to a letter it stands for")
            #expect(ContactsModel.thinned(letters, height: 26 * 14).map(\.title) == letters)
        }
        try await step("the books are grouped under their account, and a filter shows only the books chosen") {
            #expect(model.bookGroups.map(\.account.address) == ["anna@example.org", "home@example.org"])
            #expect(model.bookGroups[0].books.map(\.id) == [contacts.books[0], contacts.books[1]])
            #expect(model.bookGroups[1].books.map(\.id) == [contacts.books[2]])
            model.shownBooks = [contacts.books[0], contacts.books[2]]
            await model.settled()
            #expect(Set(names(model)) == ["Anna Lind", "Bo Berg"])
            model.shownBooks = []
            await model.settled()
            #expect(model.sections.isEmpty, "no book chosen shows none")
            model.shownBooks = nil
            await model.settled()
            #expect(names(model).count == 10)
        }
        try await step("the contact shown beside the list moves on when it is removed or hidden by a search") {
            let ids = model.sections.flatMap(\.contacts).map(\.id)
            let order = names(model)
            let target = ids[order.firstIndex(of: "Anna Lind") ?? 0]
            let next = ids[(order.firstIndex(of: "Anna Lind") ?? 0) + 1]
            model.selected = target
            await contacts.mail.changeContacts { $0.remove(target) }
            model.reload()
            await model.settled()
            #expect(model.selected == next)
            model.searchText = "Adam"
            await model.settled()
            #expect(model.selected == model.sections.flatMap(\.contacts).first?.id, "a search that hides it moves it")
            model.searchText = ""
            await model.settled()
        }
        try await step("a deleted contact leaves the stack, and a card hidden by a search stays") {
            let ids = model.sections.flatMap(\.contacts).map(\.id)
            model.path = ids.prefix(2).map { $0 }
            await contacts.mail.changeContacts { $0.remove(ids[1]) }
            model.reload()
            await model.settled()
            #expect(model.path == [ids[0]])
            model.searchText = "zorro"
            await model.settled()
            #expect(model.path == [ids[0]], "the contact is still a contact")
            model.searchText = ""
            await model.settled()
        }
        try await step("a list the engine cannot read shows the failure, and reading again clears it") {
            await contacts.mail.changeContacts { $0.failing["contacts.list"] = "server_failed" }
            model.reload()
            await model.settled()
            #expect(model.failed)
            await contacts.mail.changeContacts { $0.failing = [:] }
            model.reload()
            await model.settled()
            #expect(!model.failed)
        }
        try await step("pictures: the longest unread make room, the recent are not read again") {
            let png = try #require(testPNG(width: 4, height: 4))
            var ids: [String] = []
            for index in 0..<12 { ids.append(await contacts.add("P\(index)", in: contacts.books[0], photo: png)) }
            for id in ids { _ = await ContactPhotos.photo(id, app: contacts.app, held: 8) }
            let before = await contacts.world.commands("contacts.photo").count
            for id in ids[8...] { _ = await ContactPhotos.photo(id, app: contacts.app, held: 8) }
            #expect(await contacts.world.commands("contacts.photo").count == before, "the recent ones were held")
            _ = await ContactPhotos.photo(ids[0], app: contacts.app, held: 8)
            #expect(await contacts.world.commands("contacts.photo").count == before + 1, "the oldest was let go")
        }
        try await step("a picture is read once, held until the contact changes, and the card shows the new one") {
            let first = try #require(testPNG(width: 4, height: 4))
            let maja = await contacts.add("Maja", in: contacts.books[0], photo: first)
            #expect(await ContactPhotos.photo(maja, app: contacts.app) == first)
            let second = try #require(testPNG(width: 8, height: 8))
            await contacts.mail.changeContacts { $0.change(maja) { $0.photo = second } }
            #expect(await ContactPhotos.photo(maja, app: contacts.app) == first, "held until the contact changes")
            await contacts.world.broadcastContacts(contacts.anna, changed: [maja])
            try await waitUntil("the contact stamped") { contacts.app.contactStamp(maja) > 0 }
            #expect(await ContactPhotos.photo(maja, app: contacts.app) == second)
            let card = PersonCardModel(app: contacts.app, request: PersonRequest(contact: maja))
            let looking = Task { await card.observe() }
            defer { looking.cancel() }
            try await waitUntil("the card's picture") { card.photo != nil }
            #expect(card.photo == second)
            #expect(await contacts.mail.changeContacts { $0.fetchedPhotos } == [maja], "the card asks a server keeping photos apart")
        }
        try await step("a picture claiming more than the bound is never decoded, and other bytes of the same length are not served from the cache") {
            #expect(ContactPhotos.thumbnail(SyntheticImage.png(width: 65, height: 1), pixels: 16, maxSide: 64) == nil)
            #expect(ContactPhotos.thumbnail(SyntheticImage.png(width: 1, height: 65), pixels: 16, maxSide: 64) == nil)
            #expect(ContactPhotos.thumbnail(SyntheticImage.png(width: 40, height: 20), pixels: 16, maxSide: 64) != nil)
            #expect(ContactPhotos.safe(SyntheticImage.png(width: 65, height: 1), maxSide: 64) == nil)
            #expect(ContactPhotos.safe(SyntheticImage.png(width: 64, height: 1), maxSide: 64) != nil)
            let good = try #require(testPNG(width: 2, height: 2))
            #expect(ContactPhotos.image(for: "c4242", data: good, pixels: 8) != nil)
            #expect(ContactPhotos.image(for: "c4242", data: Data(repeating: 0, count: good.count), pixels: 8) == nil)
        }
        try await step("add is offered by what the books allow: none, read-only, writable") {
            let anna = contacts.anna
            await contacts.mail.changeContacts { $0.setBooks([AddressBookRow(id: "b1", account: anna, name: "Shared", readOnly: true)]) }
            await contacts.world.broadcastContacts(anna)
            try await waitUntil("only a read-only book") { model.addState == .readOnly }
            await contacts.mail.changeContacts { $0.setBooks([]) }
            model.reload()
            await model.settled()
            #expect(model.addState == .noBook, "no account has contacts: Add account")
            await contacts.mail.changeContacts { $0.setBooks([AddressBookRow(id: "b1", account: anna, name: "Own")]) }
            await contacts.world.broadcastContacts(anna)
            try await waitUntil("a writable book") { model.canAdd }
            #expect(model.addState == .canAdd)
        }
    }
}
