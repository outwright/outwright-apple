// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The scalars, listed by hand, that show as nothing or as a space or steer the text around
/// them: nothing offered may hold one, whatever check `of` makes.
let hiddenScalars: Set<UInt32> = [
    0x00, 0x09, 0x0A, 0x0D, 0x1F, 0x20, 0x7F, 0x85, 0x9F, 0xA0, 0xAD, 0x034F, 0x061C, 0x115F, 0x1160, 0x17B4,
    0x180E, 0x2000, 0x200A, 0x200B, 0x200C, 0x200D, 0x200E, 0x200F, 0x2028, 0x2029, 0x202A, 0x202E, 0x202F,
    0x205F, 0x2060, 0x2064, 0x2066, 0x2069, 0x206F, 0x2800, 0x3000, 0x3164, 0xFE00, 0xFE0F, 0xFEFF, 0xFFA0,
    0xFFF9, 0xFFFB, 0xE0001, 0xE0020, 0xE0100
]

/// Always downloading pictures from a sender or a domain: what the pictures bar offers, what
/// choosing it does to the conversation open, and the list in Settings.
@MainActor @Suite struct PictureSendersTests {
    private static let remote = #"<img src="https://img.example.org/a.png">"#

    private func opened(_ world: MailWorld, _ id: String) async -> ThreadModel {
        let model = ThreadModel(app: world.app, message: id)
        await model.open()
        await model.settled()
        return model
    }

    /// The engine's address is offered, and its domain when it is the address's own; an address
    /// that is none, or holds a character that hides, offers nothing.
    @Test func theOfferIsTheEnginesAddressAndItsOwnDomain() {
        #expect(PictureSenderOffer.of("news@shop.example", domain: "shop.example")
            == PictureSenderOffer(address: "news@shop.example", domain: "shop.example"))
        #expect(PictureSenderOffer.of("bo@gmail.com", domain: nil) == PictureSenderOffer(address: "bo@gmail.com", domain: nil))
        // A domain that only looks like the address's is none of it.
        #expect(PictureSenderOffer.of("bo@evilexample.org", domain: "example.org")?.domain == nil)
        #expect(PictureSenderOffer.of("bo@example.org.evil.example", domain: "example.org")?.domain == nil)
        #expect(PictureSenderOffer.of("bo@example.org", domain: "evil.example")?.domain == nil)
        for none in ["", "bo", "bo@", "@example.org", "bo@localhost", "Bo@example.org", "bo@exa\u{202E}mple.org",
            "b\u{200B}o@example.org", "bo@example.org\u{2066}", "bo\u{00AD}@example.org", "bo\u{3164}@example.org",
            "bo@exa\u{FE0F}mple.org", "bo @example.org", "bo@example.org\n"] {
            #expect(PictureSenderOffer.of(none, domain: nil) == nil, "\(none.debugDescription)")
        }
    }

    /// Each scalar that hides, in the address or its domain: nothing offered holds it.
    @Test func noHiddenScalarIsEverOffered() {
        for value in hiddenScalars.sorted() {
            guard let scalar = Unicode.Scalar(value) else { continue }
            let hidden = String(Character(scalar))
            for text in ["b\(hidden)o@example.org", "bo@exa\(hidden)mple.org", "bo@example.org\(hidden)"] {
                let domain = text.split(separator: "@").last.map(String.init)
                guard let offer = PictureSenderOffer.of(text, domain: domain, shownAddress: text, shownDomain: domain)
                else { continue }
                let shown = [offer.address, offer.shownAddress, offer.domain ?? "", offer.shownDomain ?? ""]
                #expect(!shown.contains { $0.unicodeScalars.contains { hiddenScalars.contains($0.value) } }, "\(text.debugDescription)")
            }
        }
    }

    /// A domain in Unicode is offered by its key and shown as the engine shows it; a shown form
    /// that hides anything is not shown.
    @Test func theOfferShowsTheEnginesDisplayForm() {
        let offer = PictureSenderOffer.of(
            "åsa@xn--exmple-cua.se", domain: "xn--exmple-cua.se", shownAddress: "åsa@exämple.se", shownDomain: "exämple.se")
        #expect(offer?.address == "åsa@xn--exmple-cua.se")
        #expect(offer?.domain == "xn--exmple-cua.se")
        #expect(offer?.shownAddress == "åsa@exämple.se")
        #expect(offer?.shownDomain == "exämple.se")
        let hiding = PictureSenderOffer.of(
            "bo@example.org", domain: "example.org", shownAddress: "bo@exa\u{202E}mple.org", shownDomain: "exa\u{200B}mple.org")
        #expect(hiding?.shownAddress == "bo@example.org")
        #expect(hiding?.shownDomain == "example.org")
    }

    /// Archive and the owner's own folders allow a listed sender's pictures as the Inbox does.
    @Test func archiveAndOtherFoldersAllowPictures() async throws {
        var ids: [String] = []
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            await mail.addFolder(account, "Projects")
            for kind in [MailFolderKind.archive, .other] {
                let id = await mail.add(account, kind)
                await mail.setBody(id, FakeMailEngine.Body(html: Self.remote))
                ids.append(id)
            }
        }
        try await world.app.client.allowPictures(sender: "bo@example.org")
        for id in ids {
            let model = await opened(world, id)
            #expect(model.items.last?.allowsRemote == true)
            #expect(model.pictureOffer(id)?.address == "bo@example.org")
        }
    }

    /// The bar offers what the engine says: no domain for a mail provider everyone shares.
    @Test func theBarOffersWhatTheEngineWouldKeep() async throws {
        var shop = ""
        var gmail = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            shop = await mail.add(account, from: "News@Shop.example")
            gmail = await mail.add(account, from: "bo@gmail.com")
            for id in [shop, gmail] { await mail.setBody(id, FakeMailEngine.Body(html: Self.remote)) }
        }
        #expect(await opened(world, shop).pictureOffer(shop) == PictureSenderOffer(address: "news@shop.example", domain: "shop.example"))
        #expect(await opened(world, gmail).pictureOffer(gmail) == PictureSenderOffer(address: "bo@gmail.com", domain: nil))
    }

    /// Opened from Junk, a message's pictures stay shut even were the engine to say they are
    /// allowed; so do Sent's and Drafts'.
    @Test func junkNeverShowsPicturesWhateverTheEngineSays() async throws {
        var ids: [String] = []
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            for kind in [MailFolderKind.junk, .trash, .sent, .drafts] {
                let id = await mail.add(account, kind)
                await mail.setBody(id, FakeMailEngine.Body(html: Self.remote, picturesAllowed: true))
                ids.append(id)
            }
        }
        for id in ids {
            let model = await opened(world, id)
            #expect(model.items.last?.allowsRemote == false)
            #expect(model.pictureOffer(id) == nil)
        }
        let junk = await opened(world, ids[0])
        junk.allowPictures(ids[0])
        #expect(junk.items.last?.allowsRemote == false)
    }

    /// A message whose folder the app does not know (yet) is handled as Junk's: its links and
    /// pictures stay shut whatever the engine says, and nothing is offered; but it is not said to be
    /// in Junk (no Junk bar, no Not junk) until its folder is known to be Junk.
    @Test func testUnknownFolderKindIsTreatedAsJunk() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            id = await mail.add(account, .junk)
            await mail.setBody(id, FakeMailEngine.Body(html: Self.remote, picturesAllowed: true))
        }
        world.app.engineFolders = []
        let model = await opened(world, id)
        #expect(model.shutsContent)
        #expect(!model.isInJunk)
        #expect(model.items.last?.allowsRemote == false)
        #expect(model.pictureOffer(id) == nil)
        model.allowPictures(id)
        #expect(model.items.last?.allowsRemote == false)
    }

    /// A message from a sender on the list opens with its pictures, as if Download pictures had
    /// been chosen; one from anyone else asks as before.
    @Test func aSenderOnTheListOpensWithPictures() async throws {
        var allowed = ""
        var other = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            allowed = await mail.add(account, from: "bo@example.org")
            other = await mail.add(account, from: "eva@elsewhere.example")
            for id in [allowed, other] { await mail.setBody(id, FakeMailEngine.Body(html: Self.remote)) }
        }
        try await world.app.client.allowPictures(sender: "bo@example.org")
        #expect(await opened(world, allowed).items.last?.allowsRemote == true)
        #expect(await opened(world, other).items.last?.allowsRemote == false)
    }

    /// Always download from the sender keeps them on the engine's list and downloads the pictures
    /// of every message of theirs open in the conversation; another sender's stay shut.
    @Test func alwaysDownloadingOpensTheSendersPicturesInTheConversation() async throws {
        var ids: [String] = []
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            for from in ["bo@example.org", "eva@elsewhere.example", "Bo@Example.org"] {
                let id = await mail.add(account, subject: "Hej", thread: "t", from: from)
                await mail.setBody(id, FakeMailEngine.Body(html: Self.remote))
                ids.append(id)
            }
        }
        let model = await opened(world, ids[2])
        for id in ids.prefix(2) { await model.toggle(id) }
        #expect(model.pictureOffer(ids[2]) == PictureSenderOffer(address: "bo@example.org", domain: "example.org"))
        model.alwaysAllowPictures(ids[2], domain: false)
        await model.settled()
        let asked = await world.commands("mail.allow_pictures")
        #expect(asked.map { $0.params["message"] } == [ids[2]])
        #expect(asked.first?.params["domain"] == nil)
        #expect(model.items.map(\.allowsRemote) == [true, false, true])
        #expect(await world.mail.pictureSenders == ["bo@example.org"])
    }

    /// By domain, the domain is kept.
    @Test func alwaysDownloadingFromTheDomainKeepsTheDomain() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            id = await mail.add(account, from: "news@shop.example")
            await mail.setBody(id, FakeMailEngine.Body(html: Self.remote))
        }
        let model = await opened(world, id)
        model.alwaysAllowPictures(id, domain: true)
        await model.settled()
        #expect(await world.commands("mail.allow_pictures").first?.params["domain"] == "yes")
        #expect(model.items.last?.allowsRemote == true)
        #expect(await world.mail.pictureSenders == ["shop.example"])
    }

    /// Nothing is offered, and nothing is kept, in Junk, in the Trash, or for content that may have
    /// been changed on the way.
    @Test func neverInJunkTrashOrForContentChangedOnTheWay() async throws {
        var junk = ""
        var trash = ""
        var unvouched = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            junk = await mail.add(account, .junk)
            trash = await mail.add(account, .trash)
            unvouched = await mail.add(account)
            for id in [junk, trash] { await mail.setBody(id, FakeMailEngine.Body(html: Self.remote)) }
            await mail.setBody(unvouched, FakeMailEngine.Body(
                html: Self.remote, protection: ["decryption": .string("decrypted"), "allows_remote_content": .bool(false)]))
        }
        try await world.app.client.allowPictures(sender: "bo@example.org")
        for id in [junk, trash, unvouched] {
            let model = await opened(world, id)
            #expect(model.pictureOffer(id) == nil)
            #expect(model.items.last?.allowsRemote == false)
            model.alwaysAllowPictures(id, domain: false)
            await model.settled()
            #expect(model.items.last?.allowsRemote == false)
        }
        #expect(await world.commands("mail.allow_pictures").count == 1)
    }

    /// Settings shows a domain in Unicode as the engine shows it, and removes it by its key.
    @Test func settingsShowsTheDisplayFormAndRemovesByTheKey() async throws {
        let world = try await MailWorld.make { _ in }
        try await world.app.client.allowPictures(sender: "xn--exmple-cua.se")
        let model = PictureSendersModel(app: world.app)
        await model.load()
        #expect(model.senders == [PictureSenderEntry(sender: "xn--exmple-cua.se", shown: "exämple.se")])
        await model.remove("xn--exmple-cua.se")
        #expect(await world.mail.pictureSenders.isEmpty)
    }

    /// Settings lists the senders in the order the owner reads them, by what is shown, not by key.
    @Test func settingsSortsByWhatIsShown() async throws {
        let world = try await MailWorld.make { _ in }
        for sender in ["xn--exmple-cua.se", "fabrik.example", "anna@example.org"] {
            try await world.app.client.allowPictures(sender: sender)
        }
        let model = PictureSendersModel(app: world.app)
        await model.load()
        #expect(model.senders.map(\.shown) == ["anna@example.org", "exämple.se", "fabrik.example"])
    }

    /// Settings lists the senders and domains, and removing one takes it off the engine's list; a
    /// list not read and a removal not made are told apart.
    @Test func settingsListsTheSendersAndRemovesOne() async throws {
        let world = try await MailWorld.make { _ in }
        for sender in ["bo@example.org", "shop.example"] {
            try await world.app.client.allowPictures(sender: sender)
        }
        let model = PictureSendersModel(app: world.app)
        await model.load()
        #expect(model.senders.map(\.sender) == ["bo@example.org", "shop.example"])
        await model.remove("bo@example.org")
        #expect(model.senders.map(\.sender) == ["shop.example"])
        #expect(await world.mail.pictureSenders == ["shop.example"])
        #expect(model.failure == nil)
        await world.mail.fail("mail.forget_pictures")
        await model.remove("shop.example")
        #expect(model.failure == .remove)
        #expect(model.senders.map(\.sender) == ["shop.example"])
        await world.mail.fail("mail.picture_senders")
        await model.load()
        #expect(model.failure == .load)
        await world.mail.succeed("mail.picture_senders")
        await model.load()
        #expect(model.failure == nil)
    }
}
