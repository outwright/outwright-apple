// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import ImageIO
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

@MainActor @Suite struct ContactEditorModelTests {
    /// Anna's writable "Anna work" and read-only "Shared", Home's writable "Home".
    private func world() async throws -> ContactsWorld {
        try await ContactsWorld.make(books: [("Anna work", false), ("Shared", true)], home: [("Home", false)])
    }

    private func editor(_ contacts: ContactsWorld, editing: String? = nil, prefill: MailAddress? = nil) async
        -> ContactEditorModel {
        let model = ContactEditorModel(app: contacts.app, editing: editing, prefill: prefill)
        await model.load()
        return model
    }

    private func maja(_ contacts: ContactsWorld, family: String = "Ek") async -> String {
        await contacts.add("Maja", family: family, in: contacts.books[0], email: "maja@example.org")
    }

    private func stored(_ contacts: ContactsWorld, _ id: String) async -> FakeContacts.Contact? {
        await contacts.mail.changeContacts { $0.contact(id) }
    }

    /// An edit goes to the engine with only what the owner changed, and the list hears of it.
    @Test func testEditContact() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        let model = await editor(contacts, editing: id)
        #expect(model.details.familyName == "Ek")
        #expect(model.book == contacts.books[0])
        let before = contacts.app.contactChanges
        model.details.familyName = "Berg"
        model.details.emails.append(ContactEntry(label: "home", value: "m@example.org"))
        _ = try await model.save()
        let saved = try #require(await stored(contacts, id))
        #expect(saved.fields.familyName == "Berg")
        #expect(saved.fields.emails.count == 2)
        #expect(saved.fields.name == "Maja Berg", "a changed name is not held back by an old display name")
        let sent = try #require(await contacts.mail.changeContacts { $0.saves.last })
        #expect(sent["id"] == id && sent["version"] == "v1" && sent["family_name"] == "Berg" && sent["given_name"] == nil)
        #expect(sent["phones"] == nil, "what was not changed is not sent")
        #expect(contacts.app.contactChanges > before)
    }

    /// A new contact's save the engine did not answer may have made it: Save again makes no second one.
    @Test func aNewContactSaveNotAnsweredIsNotMadeAgain() async throws {
        let contacts = try await world()
        let model = await editor(contacts)
        model.details.givenName = "Maja"
        await contacts.mail.fail("contacts.save", code: "not_answered")
        await #expect(throws: ContactEditError.notSaved) { _ = try await model.save() }
        await contacts.mail.succeed("contacts.save")
        await #expect(throws: ContactEditError.notSaved) { _ = try await model.save() }
        #expect(await contacts.mail.changeContacts { $0.saves }.isEmpty)
    }

    /// A new contact's save whose connection closed after it was asked of the engine may have made
    /// it, as one not answered may; one closed before it went did nothing.
    @Test func aNewContactSaveCutOffAfterItWentIsNotMadeAgain() async throws {
        let contacts = try await world()
        let model = await editor(contacts)
        model.details.givenName = "Maja"
        await contacts.mail.hold("contacts.save")
        let saving = Task { try? await model.save() }
        try await contacts.mail.whenHeld("contacts.save")
        await contacts.world.engine.close()
        #expect(await saving.value == nil)
        await contacts.mail.release("contacts.save")
        #expect(model.madeUnconfirmed)
    }

    @Test func aNewContactSaveCutOffBeforeItWentIsAPlainFailure() async throws {
        let contacts = try await world()
        let model = await editor(contacts)
        model.details.givenName = "Maja"
        await contacts.world.engine.close()
        await #expect(throws: ContactEditError.notSaved) { _ = try await model.save() }
        #expect(!model.madeUnconfirmed)
    }

    @Test func anEditWhoseContactCannotBeReadSaysSoAndSavesNothing() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        await contacts.mail.fail("contacts.get")
        let model = await editor(contacts, editing: id)
        #expect(model.loadFailed)
        model.details.givenName = "Someone"
        #expect(!model.canSave)
    }

    @Test func aPhotoThatCannotBeUsedSaysSoAndKeepsTheOldOne() async throws {
        let contacts = try await world()
        let model = await editor(contacts)
        let picture = try #require(testPNG(width: 40, height: 40))
        await model.usePhoto(picture)
        let kept = try #require(model.photo)
        #expect(!model.photoFailed)
        await model.usePhoto(Data("not a picture".utf8))
        #expect(model.photoFailed)
        #expect(model.photo == kept)
        await model.usePhoto(nil)
        #expect(model.photoFailed)
        await model.usePhoto(picture)
        #expect(!model.photoFailed)
    }

    @Test func newContactDefaultsToCurrentAccountsFirstBook() async throws {
        let contacts = try await world()
        let first = await editor(contacts)
        #expect(first.book == contacts.books[0], "no account in view: the first account's first book")
        let inbox = await contacts.mail.folder(contacts.home, .inbox)
        contacts.app.open(inbox)
        let model = await editor(contacts)
        #expect(model.book == contacts.books[2])
    }

    @Test func readOnlyBooksAreNotOffered() async throws {
        let contacts = try await world()
        let model = await editor(contacts)
        #expect(model.writableBooks.flatMap(\.books).map(\.id) == [contacts.books[0], contacts.books[2]])
        #expect(model.writableBooks.map(\.account.id) == [contacts.anna, contacts.home])
    }

    @Test func accountWithOnlyReadOnlyBooksFallsToNext() async throws {
        let contacts = try await ContactsWorld.make(books: [("Shared", true)], home: [("Home", false)])
        let model = await editor(contacts)
        #expect(model.writableBooks.map(\.account.id) == [contacts.home])
        #expect(model.book == contacts.books[1])
    }

    @Test func prefilledAddressBecomesFirstEmail() async throws {
        let contacts = try await world()
        let model = await editor(contacts, prefill: MailAddress(name: "Stina Berg", email: "stina@example.org"))
        #expect(model.details.emails == [ContactEntry(label: "", value: "stina@example.org")])
        #expect(model.details.givenName == "Stina")
        #expect(model.details.familyName == "Berg")
        let bare = await editor(contacts, prefill: MailAddress(email: "x@example.org"))
        #expect(bare.details.givenName.isEmpty && bare.details.emails.first?.value == "x@example.org")
    }

    @Test func jobTitleAndPhotoAreSaved() async throws {
        let contacts = try await world()
        let photo = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        let model = await editor(contacts)
        model.details.givenName = "Maja"
        model.details.title = "  Chef "
        model.photo = photo
        let id = try await model.save()
        let saved = try #require(await stored(contacts, id))
        #expect(saved.fields.title == "Chef")
        #expect(saved.photo == photo)
        let edit = await editor(contacts, editing: id)
        #expect(edit.photo == photo)
        edit.photo = nil
        #expect(edit.hasChanges)
        _ = try await edit.save()
        #expect(await stored(contacts, id)?.photo == nil, "a removed photo goes")
        #expect(await stored(contacts, id)?.fields.title == "Chef")
    }

    @Test func pickedPhotoIsScaledDownToAJPEG() throws {
        let big = try #require(testPNG(width: 1_200, height: 900))
        let prepared = try #require(ContactPhotos.prepared(big))
        #expect(prepared.starts(with: [0xFF, 0xD8]), "a JPEG")
        let source = try #require(CGImageSourceCreateWithData(prepared as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let width = try #require((properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue)
        let height = try #require((properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue)
        #expect(max(width, height) == 512)
        #expect(ContactPhotos.prepared(Data("not a picture".utf8)) == nil)
    }

    @Test func anOddEmailIsFlaggedButStillSaved() async throws {
        #expect(!ContactEditorModel.looksWrong(email: "maja@example.org"))
        #expect(!ContactEditorModel.looksWrong(email: ""))
        for odd in ["maja", "maja@", "@example.org", "maja@example", "ma ja@example.org", "a@b@example.org"] {
            #expect(ContactEditorModel.looksWrong(email: odd), "\(odd)")
        }
        let contacts = try await world()
        let model = await editor(contacts)
        model.details.emails = [ContactEntry(label: "work", value: "maja")]
        #expect(model.canSave)
        let id = try await model.save()
        #expect(await stored(contacts, id)?.fields.emails.map(\.value) == ["maja"])
    }

    @Test func editorSaysWhenThereIsNoBook() async throws {
        let contacts = try await ContactsWorld.make(books: [("Shared", true)], home: [])
        let model = await editor(contacts)
        #expect(model.hasNoBook)
    }

    @Test func emptyContactCannotBeSaved() async throws {
        let contacts = try await world()
        let model = await editor(contacts)
        #expect(!model.canSave)
        await #expect(throws: ContactEditError.empty) { try await model.save() }
        model.details.emails = [ContactEntry(label: "", value: "   ")]
        #expect(!model.canSave, "blank rows are nothing")
        model.details.givenName = "Maja"
        #expect(model.canSave)
        model.book = nil
        #expect(!model.canSave)
        await #expect(throws: ContactEditError.noBook) { try await model.save() }
    }

    @Test func newContactIsSavedTrimmed() async throws {
        let contacts = try await world()
        let model = await editor(contacts)
        model.details.givenName = " Maja "
        model.details.phones = [ContactEntry(label: "mobile", value: "070 1"), ContactEntry(label: "home", value: "")]
        let id = try await model.save()
        let saved = try #require(await stored(contacts, id))
        #expect(saved.fields.givenName == "Maja")
        #expect(saved.fields.phones.map(\.value) == ["070 1"], "blank rows dropped")
        #expect(saved.book == contacts.books[0])
    }

    @Test func aRefusedSaveSaysSo() async throws {
        let contacts = try await world()
        await contacts.mail.changeContacts { $0.failing["contacts.save"] = "server_failed" }
        let model = await editor(contacts)
        model.details.givenName = "Maja"
        await #expect(throws: ContactEditError.notSaved) { try await model.save() }
    }

    @Test func anEditedEntryKeepsWhereItCameFromWhenAnotherIsRemoved() async throws {
        let contacts = try await world()
        let fields = ContactFields(
            givenName: "Maja",
            emails: [
                ContactEntry(label: "work", value: "maja@example.org", origin: 0),
                ContactEntry(label: "home", value: "m@example.org", origin: 1)
            ],
            addresses: [
                ContactPlace(label: "work", street: "Storgatan 1", origin: 0),
                ContactPlace(label: "home", street: "Lillgatan 2", origin: 1)
            ])
        let id = await contacts.mail.changeContacts { $0.add(fields, in: contacts.books[0]) }
        let model = await editor(contacts, editing: id)
        model.details.emails.removeFirst()
        model.details.emails[0].value = " m2@example.org "
        model.details.addresses.removeFirst()
        model.details.addresses[0].street = "Lillgatan 3"
        _ = try await model.save()
        let saved = try #require(await stored(contacts, id))
        #expect(saved.fields.emails == [ContactEntry(label: "home", value: "m2@example.org", origin: 1)])
        #expect(saved.fields.addresses.map(\.origin) == [1])
    }

    @Test func hasChangesOnlyAfterAnEdit() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        let model = await editor(contacts, editing: id)
        #expect(!model.hasChanges)
        model.details.note = "x"
        #expect(model.hasChanges)
        let fresh = await editor(contacts, prefill: MailAddress(email: "a@example.org"))
        #expect(!fresh.hasChanges, "a prefilled address is not typed input")
    }

    @Test func deleteGoesToTheEngine() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        let model = await editor(contacts, editing: id)
        try await model.delete()
        #expect(await stored(contacts, id) == nil)
        #expect(await contacts.world.commands("contacts.delete").map(\.params) == [["id": id]])
    }

    @Test func photoOfSameLengthButOtherBytesIsNotServedFromCache() throws {
        let png = Data(
            base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/q842iQAAAABJRU5ErkJggg==")
        let good = try #require(png)
        #expect(ContactPhotos.image(for: "c4242", data: good, pixels: 8) != nil)
        let broken = Data(repeating: 0, count: good.count)
        #expect(ContactPhotos.image(for: "c4242", data: broken, pixels: 8) == nil)
    }

    @Test func photoWithASidePastTheCapIsNeverDecoded() {
        #expect(ContactPhotos.thumbnail(SyntheticImage.png(width: 9_000, height: 1), pixels: 64) == nil)
        #expect(ContactPhotos.thumbnail(SyntheticImage.png(width: 1, height: 9_000), pixels: 64) == nil)
        #expect(ContactPhotos.thumbnail(SyntheticImage.png(width: 200, height: 100), pixels: 64) != nil)
        #expect(ContactPhotos.safe(SyntheticImage.png(width: 8_001, height: 1)) == nil)
    }

    /// What Graph cannot hold is not offered: a fourth address, a second mobile, an `other` phone,
    /// two addresses of one kind.
    @Test func editorLimitsForMicrosoft() async throws {
        let contacts = try await ContactsWorld.make(books: [("Contacts", false)], home: [], graph: true)
        let model = await editor(contacts)
        #expect(model.book == contacts.books[0])
        model.details.emails = (1...3).map { ContactEntry(label: "other", value: "e\($0)@example.org") }
        #expect(!model.canAddEmail)
        model.details.phones = [ContactEntry(label: "mobile", value: "1"), ContactEntry(label: "work", value: "2")]
        #expect(!model.phoneLabels(for: 1).contains("mobile"))
        #expect(model.phoneLabels(for: 0).contains("mobile"))
        #expect(!model.phoneLabels(for: 0).contains("other"))
        #expect(model.newPhoneLabel == "work")
        model.details.addresses = [ContactPlace(label: "home"), ContactPlace(label: "work")]
        #expect(model.addressLabels(for: 1) == ["work", "other"])
        #expect(model.newAddressLabel == "other")
        model.details.addresses.append(ContactPlace(label: "other"))
        #expect(!model.canAddAddress)
    }

    @Test func editorUnlimitedForOwnServer() async throws {
        let contacts = try await world()
        let model = await editor(contacts)
        model.details.emails = (1...5).map { ContactEntry(label: "work", value: "e\($0)@example.org") }
        #expect(model.canAddEmail)
        model.details.phones = [ContactEntry(label: "mobile", value: "1")]
        #expect(model.phoneLabels(for: 1) == ["mobile", "work", "home", "other"])
        model.details.addresses = (1...4).map { _ in ContactPlace(label: "home") }
        #expect(model.canAddAddress)
        #expect(model.addressLabels(for: 0) == ["home", "work", "other"])
    }

    /// A CardDAV contact takes a phone with no label, or one of its own: it is saved as it is.
    @Test func ownServerTakesAPhoneWithoutALabel() async throws {
        let contacts = try await world()
        let model = await editor(contacts)
        model.details.givenName = "Sari"
        model.details.phones = [ContactEntry(label: "", value: "0700000000"), ContactEntry(label: "fax", value: "1")]
        #expect(!model.isOverLimits && model.canSave)
    }

    /// Rows typed for an own-server book that Graph cannot hold keep a Microsoft book from saving
    /// until they fit: nothing is dropped on the way.
    @Test func switchingToAMicrosoftBookOverItsLimitsBlocksSaving() async throws {
        var own = ""
        var microsoft = ""
        let world = try await MailWorld.make { mail in
            let ownAccount = await mail.addAccount("own@example.org")
            let msAccount = await mail.addAccount("ms@example.org")
            (own, microsoft) = await mail.changeContacts {
                ($0.addBook("Own", account: ownAccount), $0.addBook("Contacts", account: msAccount, graph: true))
            }
        }
        let model = ContactEditorModel(app: world.app, editing: nil, prefill: nil)
        await model.load()
        model.book = own
        model.details.givenName = "Many"
        model.details.emails = (1...4).map { ContactEntry(label: "work", value: "m\($0)@example.org") }
        model.details.phones = [ContactEntry(label: "mobile", value: "1"), ContactEntry(label: "mobile", value: "2")]
        #expect(model.canSave && !model.isOverLimits)

        model.book = microsoft
        #expect(model.isOverLimits && !model.canSave)
        model.details.emails.removeLast()
        model.details.phones[1].label = "work"
        #expect(!model.isOverLimits && model.canSave)
        model.details.addresses = [ContactPlace(label: "home", street: "A"), ContactPlace(label: "home", street: "B")]
        #expect(model.isOverLimits)
    }
}

/// A PNG of one colour, of the size given.
func testPNG(width: Int, height: Int) -> Data? {
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage() else { return nil }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
        return nil
    }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
}
