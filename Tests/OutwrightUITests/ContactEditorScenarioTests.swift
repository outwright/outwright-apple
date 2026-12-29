// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import ImageIO
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// A contact written, as the owner does it: where a new one goes, what it holds and what is
/// flagged, what an edit sends, the picture, what a Microsoft book cannot hold, and a save the
/// engine did not answer. Anna's writable "Anna work" and read-only "Shared", Home's "Home".
@MainActor @Suite struct ContactEditorScenarioTests {
    private func world() async throws -> ContactsWorld {
        try await ContactsWorld.make(books: [("Anna work", false), ("Shared", true)], home: [("Home", false)])
    }

    private func editor(_ contacts: ContactsWorld, editing: String? = nil, prefill: MailAddress? = nil) async
        -> ContactEditorModel {
        let model = ContactEditorModel(app: contacts.app, editing: editing, prefill: prefill)
        await model.load()
        return model
    }

    private func stored(_ contacts: ContactsWorld, _ id: String) async -> FakeContacts.Contact? {
        await contacts.mail.changeContacts { $0.contact(id) }
    }

    @Test(.scenario) func aContactWrittenFromStartToSave() async throws {
        let contacts = try await world()
        defer { contacts.world.close() }

        try await step("a new contact goes to the first account's first writable book, or the account in view's") {
            let first = await editor(contacts)
            #expect(first.book == contacts.books[0], "no account in view: the first account's first book")
            #expect(first.writableBooks.flatMap(\.books).map(\.id) == [contacts.books[0], contacts.books[2]])
            #expect(first.writableBooks.map(\.account.id) == [contacts.anna, contacts.home])
            let inbox = await contacts.mail.folder(contacts.home, .inbox)
            contacts.app.open(inbox)
            #expect(await editor(contacts).book == contacts.books[2])
            contacts.app.open(await contacts.mail.folder(contacts.anna, .inbox))
        }
        try await step("an address prefilled becomes the first email and is not typed input") {
            let model = await editor(contacts, prefill: MailAddress(name: "Stina Berg", email: "stina@example.org"))
            #expect(model.details.emails == [ContactEntry(label: "", value: "stina@example.org")])
            #expect(model.details.givenName == "Stina" && model.details.familyName == "Berg" && !model.hasChanges)
            let bare = await editor(contacts, prefill: MailAddress(email: "x@example.org"))
            #expect(bare.details.givenName.isEmpty && bare.details.emails.first?.value == "x@example.org")
        }
        try await step("an empty contact cannot be saved, nor one with no book, and blank rows are nothing") {
            let model = await editor(contacts)
            #expect(!model.canSave)
            await #expect(throws: ContactEditError.empty) { try await model.save() }
            model.details.emails = [ContactEntry(label: "", value: "   ")]
            #expect(!model.canSave)
            model.details.givenName = "Maja"
            #expect(model.canSave)
            model.book = nil
            #expect(!model.canSave)
            await #expect(throws: ContactEditError.noBook) { try await model.save() }
        }
        try await step("a new contact is saved trimmed with its job title and picture, and an odd email is flagged but kept") {
            let photo = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
            let model = await editor(contacts)
            model.details.givenName = " Maja "
            model.details.title = "  Chef "
            model.details.phones = [ContactEntry(label: "mobile", value: "070 1"), ContactEntry(label: "home", value: "")]
            model.details.emails = [ContactEntry(label: "work", value: "maja")]
            model.photo = photo
            #expect(model.canSave)
            let id = try await model.save()
            let saved = try #require(await stored(contacts, id))
            #expect(saved.fields.givenName == "Maja" && saved.fields.title == "Chef" && saved.photo == photo)
            #expect(saved.fields.phones.map(\.value) == ["070 1"], "blank rows dropped")
            #expect(saved.fields.emails.map(\.value) == ["maja"] && saved.book == contacts.books[0])
            #expect(!ContactEditorModel.looksWrong(email: "maja@example.org") && !ContactEditorModel.looksWrong(email: ""))
            for odd in ["maja", "maja@", "@example.org", "maja@example", "ma ja@example.org", "a@b@example.org"] {
                #expect(ContactEditorModel.looksWrong(email: odd), "\(odd)")
            }
            let edit = await editor(contacts, editing: id)
            #expect(edit.photo == photo && !edit.hasChanges)
            edit.photo = nil
            #expect(edit.hasChanges)
            _ = try await edit.save()
            #expect(await stored(contacts, id)?.photo == nil, "a removed photo goes")
            #expect(await stored(contacts, id)?.fields.title == "Chef")
        }
        try await step("an edit sends only what the owner changed, and the list hears of it") {
            let id = await contacts.add("Maja", family: "Ek", in: contacts.books[0], email: "maja@example.org")
            let model = await editor(contacts, editing: id)
            #expect(model.details.familyName == "Ek" && model.book == contacts.books[0])
            let before = contacts.app.contactChanges
            model.details.familyName = "Berg"
            model.details.emails.append(ContactEntry(label: "home", value: "m@example.org"))
            _ = try await model.save()
            let saved = try #require(await stored(contacts, id))
            #expect(saved.fields.familyName == "Berg" && saved.fields.emails.count == 2)
            #expect(saved.fields.name == "Maja Berg", "a changed name is not held back by an old display name")
            let sent = try #require(await contacts.mail.changeContacts { $0.saves.last })
            #expect(sent["id"] == id && sent["version"] == "v1" && sent["family_name"] == "Berg" && sent["given_name"] == nil)
            #expect(sent["phones"] == nil && contacts.app.contactChanges > before)
            let fresh = await editor(contacts, editing: id)
            #expect(!fresh.hasChanges)
            fresh.details.note = "x"
            #expect(fresh.hasChanges)
        }
        try await step("an edited row keeps where it came from when another is removed") {
            let fields = ContactFields(
                givenName: "Rut",
                emails: [
                    ContactEntry(label: "work", value: "rut@example.org", origin: 0),
                    ContactEntry(label: "home", value: "r@example.org", origin: 1)
                ],
                addresses: [
                    ContactPlace(label: "work", street: "Storgatan 1", origin: 0),
                    ContactPlace(label: "home", street: "Lillgatan 2", origin: 1)
                ])
            let id = await contacts.mail.changeContacts { $0.add(fields, in: contacts.books[0]) }
            let model = await editor(contacts, editing: id)
            model.details.emails.removeFirst()
            model.details.emails[0].value = " r2@example.org "
            model.details.addresses.removeFirst()
            model.details.addresses[0].street = "Lillgatan 3"
            _ = try await model.save()
            let saved = try #require(await stored(contacts, id))
            #expect(saved.fields.emails == [ContactEntry(label: "home", value: "r2@example.org", origin: 1)])
            #expect(saved.fields.addresses.map(\.origin) == [1])
        }
        try await step("a contact that cannot be read says so and saves nothing, and a refused save says so") {
            let id = await contacts.add("Sam", in: contacts.books[0])
            await contacts.mail.fail("contacts.get")
            let unread = await editor(contacts, editing: id)
            #expect(unread.loadFailed)
            unread.details.givenName = "Someone"
            #expect(!unread.canSave)
            await contacts.mail.succeed("contacts.get")
            await contacts.mail.changeContacts { $0.failing["contacts.save"] = "server_failed" }
            let model = await editor(contacts)
            model.details.givenName = "Maja"
            await #expect(throws: ContactEditError.notSaved) { try await model.save() }
            await contacts.mail.changeContacts { $0.failing = [:] }
        }
        try await step("a new contact's save the engine did not answer is not made again") {
            let before = await contacts.mail.changeContacts { $0.saves }.count
            let model = await editor(contacts)
            model.details.givenName = "Maja"
            await contacts.mail.fail("contacts.save", code: "not_answered")
            await #expect(throws: ContactEditError.notSaved) { _ = try await model.save() }
            await contacts.mail.succeed("contacts.save")
            await #expect(throws: ContactEditError.notSaved) { _ = try await model.save() }
            #expect(await contacts.mail.changeContacts { $0.saves }.count == before)
        }
        try await step("a picture that cannot be used says so and keeps the old one, and a picked one is a JPEG of the bounded side") {
            let model = await editor(contacts)
            let picture = try #require(testPNG(width: 40, height: 40))
            await model.usePhoto(picture)
            let kept = try #require(model.photo)
            #expect(!model.photoFailed)
            await model.usePhoto(Data("not a picture".utf8))
            #expect(model.photoFailed && model.photo == kept)
            await model.usePhoto(nil)
            #expect(model.photoFailed)
            await model.usePhoto(picture)
            #expect(!model.photoFailed)
            let big = try #require(testPNG(width: 600, height: 300))
            let prepared = try #require(ContactPhotos.prepared(big))
            #expect(prepared.starts(with: [0xFF, 0xD8]), "a JPEG")
            let source = try #require(CGImageSourceCreateWithData(prepared as CFData, nil))
            let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            let width = try #require((properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue)
            let height = try #require((properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue)
            #expect(max(width, height) == 512)
            #expect(ContactPhotos.prepared(Data("not a picture".utf8)) == nil)
        }
        try await step("an own server takes any number of rows and a phone with no label, a Microsoft book what Graph can hold") {
            let anna = contacts.anna
            let microsoft = await contacts.mail.changeContacts { $0.addBook("Contacts", account: anna, graph: true) }
            let model = await editor(contacts)
            model.details.givenName = "Many"
            model.details.emails = (1...5).map { ContactEntry(label: "work", value: "e\($0)@example.org") }
            #expect(model.canAddEmail)
            model.details.phones = [ContactEntry(label: "mobile", value: "1")]
            #expect(model.phoneLabels(for: 1) == ["mobile", "work", "home", "other"])
            model.details.addresses = (1...4).map { _ in ContactPlace(label: "home") }
            #expect(model.canAddAddress && model.addressLabels(for: 0) == ["home", "work", "other"])
            model.details.phones = [ContactEntry(label: "", value: "0700000000"), ContactEntry(label: "fax", value: "1")]
            #expect(!model.isOverLimits && model.canSave)
            // The same rows under a Microsoft book do not fit: nothing is dropped, saving waits.
            model.details.emails = (1...4).map { ContactEntry(label: "work", value: "m\($0)@example.org") }
            model.details.phones = [ContactEntry(label: "mobile", value: "1"), ContactEntry(label: "mobile", value: "2")]
            model.details.addresses = []
            #expect(model.canSave && !model.isOverLimits)
            model.book = microsoft
            #expect(model.isOverLimits && !model.canSave)
            model.details.emails.removeLast()
            model.details.phones[1].label = "work"
            #expect(!model.isOverLimits && model.canSave)
            model.details.addresses = [ContactPlace(label: "home", street: "A"), ContactPlace(label: "home", street: "B")]
            #expect(model.isOverLimits)
            // What Graph cannot hold is not offered: a fourth address, a second mobile, an `other` phone.
            model.details.emails = (1...3).map { ContactEntry(label: "other", value: "e\($0)@example.org") }
            #expect(!model.canAddEmail)
            model.details.phones = [ContactEntry(label: "mobile", value: "1"), ContactEntry(label: "work", value: "2")]
            #expect(!model.phoneLabels(for: 1).contains("mobile") && model.phoneLabels(for: 0).contains("mobile"))
            #expect(!model.phoneLabels(for: 0).contains("other") && model.newPhoneLabel == "work")
            model.details.addresses = [ContactPlace(label: "home"), ContactPlace(label: "work")]
            #expect(model.addressLabels(for: 1) == ["work", "other"] && model.newAddressLabel == "other")
            model.details.addresses.append(ContactPlace(label: "other"))
            #expect(!model.canAddAddress)
        }
        try await step("deleting goes to the engine") {
            let id = await contacts.add("Dan", in: contacts.books[0])
            let model = await editor(contacts, editing: id)
            try await model.delete()
            #expect(await stored(contacts, id) == nil)
            #expect(await contacts.world.commands("contacts.delete").map(\.params).last == ["id": id])
        }
        try await step("with only read-only books there is no book, and an account with only those falls to the next") {
            let (anna, home) = (contacts.anna, contacts.home)
            await contacts.mail.changeContacts { $0.setBooks([AddressBookRow(id: "r1", account: anna, name: "Shared", readOnly: true)]) }
            #expect(await editor(contacts).hasNoBook)
            await contacts.mail.changeContacts {
                $0.setBooks([
                    AddressBookRow(id: "r1", account: anna, name: "Shared", readOnly: true),
                    AddressBookRow(id: "h1", account: home, name: "Home")
                ])
            }
            let model = await editor(contacts)
            #expect(model.writableBooks.map(\.account.id) == [home] && model.book == "h1")
        }
    }

    /// A new contact's save cut off by the engine closing: one that had gone may have made the
    /// contact, one that had not is a plain failure. Each needs its own engine, which the close ends.
    @Test(.scenario) func aSaveCutOffByTheEngineClosing() async throws {
        let after = try await world()
        defer { after.world.close() }
        try await step("closed after the save went, the contact may have been made") {
            let model = await editor(after)
            model.details.givenName = "Maja"
            await after.mail.hold("contacts.save")
            let saving = Task { try? await model.save() }
            try await after.mail.whenHeld("contacts.save")
            await after.world.engine.close()
            #expect(await saving.value == nil)
            await after.mail.release("contacts.save")
            #expect(model.madeUnconfirmed)
        }
        let before = try await world()
        defer { before.world.close() }
        try await step("closed before it went, it is a plain failure") {
            let model = await editor(before)
            model.details.givenName = "Maja"
            await before.world.engine.close()
            await #expect(throws: ContactEditError.notSaved) { _ = try await model.save() }
            #expect(!model.madeUnconfirmed)
        }
    }
}
