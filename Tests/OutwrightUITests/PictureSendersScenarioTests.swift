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
/// choosing it does to the conversation open, which folders never show pictures, and the list in
/// Settings.
@MainActor @Suite struct PictureSendersScenarioTests {
    private static let remote = #"<img src="https://img.example.org/a.png">"#

    private func opened(_ world: MailWorld, _ id: String) async -> ThreadModel {
        let model = ThreadModel(app: world.app, message: id)
        await model.open()
        await model.settled()
        return model
    }

    @Test(.scenario) func alwaysDownloadingPicturesFromASender() async throws {
        try await step("the offer is the engine's address and its own domain, and an address that hides or is none offers nothing") {
            #expect(PictureSenderOffer.of("news@shop.example", domain: "shop.example")
                == PictureSenderOffer(address: "news@shop.example", domain: "shop.example"))
            #expect(PictureSenderOffer.of("bo@gmail.com", domain: nil) == PictureSenderOffer(address: "bo@gmail.com", domain: nil))
            #expect(PictureSenderOffer.of("bo@evilexample.org", domain: "example.org")?.domain == nil)
            #expect(PictureSenderOffer.of("bo@example.org.evil.example", domain: "example.org")?.domain == nil)
            #expect(PictureSenderOffer.of("bo@example.org", domain: "evil.example")?.domain == nil)
            for none in ["", "bo", "bo@", "@example.org", "bo@localhost", "Bo@example.org", "bo@exa\u{202E}mple.org",
                "b\u{200B}o@example.org", "bo@example.org\u{2066}", "bo\u{3164}@example.org", "bo @example.org",
                "bo@example.org\n"] {
                #expect(PictureSenderOffer.of(none, domain: nil) == nil, "\(none.debugDescription)")
            }
        }
        try await step("no scalar that hides is ever in what is offered, in the address or its domain") {
            for value in hiddenScalars.sorted() {
                guard let scalar = Unicode.Scalar(value) else { continue }
                let hidden = String(Character(scalar))
                for text in ["b\(hidden)o@example.org", "bo@exa\(hidden)mple.org", "bo@example.org\(hidden)"] {
                    let domain = text.split(separator: "@").last.map(String.init)
                    guard let offer = PictureSenderOffer.of(text, domain: domain, shownAddress: text, shownDomain: domain)
                    else { continue }
                    let shown = [offer.address, offer.shownAddress, offer.domain ?? "", offer.shownDomain ?? ""]
                    #expect(
                        !shown.contains { $0.unicodeScalars.contains { hiddenScalars.contains($0.value) } },
                        "\(text.debugDescription)")
                }
            }
        }
        try await step("a domain in Unicode is offered by its key and shown as the engine shows it, unless that form hides something") {
            let offer = PictureSenderOffer.of(
                "åsa@xn--exmple-cua.se", domain: "xn--exmple-cua.se", shownAddress: "åsa@exämple.se", shownDomain: "exämple.se")
            #expect(offer?.address == "åsa@xn--exmple-cua.se" && offer?.domain == "xn--exmple-cua.se")
            #expect(offer?.shownAddress == "åsa@exämple.se" && offer?.shownDomain == "exämple.se")
            let hiding = PictureSenderOffer.of(
                "bo@example.org", domain: "example.org", shownAddress: "bo@exa\u{202E}mple.org", shownDomain: "exa\u{200B}mple.org")
            #expect(hiding?.shownAddress == "bo@example.org" && hiding?.shownDomain == "example.org")
        }

        var archived = ""
        var projects = ""
        var shop = ""
        var gmail = ""
        var shut: [String] = []
        var elsewhere = ""
        var conversation: [String] = []
        var unvouched = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            await mail.addFolder(account, "Projects")
            archived = await mail.add(account, .archive)
            projects = await mail.add(account, .other)
            shop = await mail.add(account, from: "News@Shop.example")
            gmail = await mail.add(account, from: "bo@gmail.com")
            elsewhere = await mail.add(account, from: "eva@elsewhere.example")
            for kind in [MailFolderKind.junk, .trash, .sent, .drafts] { shut.append(await mail.add(account, kind)) }
            for from in ["bo@example.org", "eva@elsewhere.example", "Bo@Example.org"] {
                conversation.append(await mail.add(account, subject: "Hej", thread: "t", from: from))
            }
            unvouched = await mail.add(account)
            for id in [archived, projects, shop, gmail, elsewhere] + conversation + [unvouched] {
                await mail.setBody(id, FakeMailEngine.Body(html: Self.remote))
            }
            for id in shut { await mail.setBody(id, FakeMailEngine.Body(html: Self.remote, picturesAllowed: true)) }
            await mail.setBody(unvouched, FakeMailEngine.Body(
                html: Self.remote, protection: ["decryption": .string("decrypted"), "allows_remote_content": .bool(false)]))
        }
        defer { world.close() }

        try await step("Archive and the owner's own folders allow a listed sender's pictures as the Inbox does") {
            try await world.app.client.allowPictures(sender: "bo@example.org")
            for id in [archived, projects] {
                let model = await opened(world, id)
                #expect(model.items.last?.allowsRemote == true)
                #expect(model.pictureOffer(id)?.address == "bo@example.org")
            }
        }
        try await step("the bar offers what the engine would keep: no domain for a mail provider everyone shares") {
            #expect(await opened(world, shop).pictureOffer(shop)
                == PictureSenderOffer(address: "news@shop.example", domain: "shop.example"))
            #expect(await opened(world, gmail).pictureOffer(gmail) == PictureSenderOffer(address: "bo@gmail.com", domain: nil))
        }
        try await step("a message from a listed sender opens with its pictures, one from anyone else asks") {
            #expect(await opened(world, elsewhere).items.last?.allowsRemote == false)
        }
        try await step("Junk, Trash, Sent and Drafts never show pictures whatever the engine says, and offer nothing") {
            for id in shut {
                let model = await opened(world, id)
                #expect(model.items.last?.allowsRemote == false)
                #expect(model.pictureOffer(id) == nil)
            }
            let junk = await opened(world, shut[0])
            junk.allowPictures(shut[0])
            #expect(junk.items.last?.allowsRemote == false)
        }
        try await step("a message whose folder is not known yet is handled as Junk's, without being said to be in Junk") {
            let known = world.app.engineFolders
            world.app.engineFolders = []
            defer { world.app.engineFolders = known }
            let model = await opened(world, shut[0])
            #expect(model.shutsContent && !model.isInJunk)
            #expect(model.items.last?.allowsRemote == false && model.pictureOffer(shut[0]) == nil)
            model.allowPictures(shut[0])
            #expect(model.items.last?.allowsRemote == false)
        }
        try await step("always download from the sender keeps them on the list and opens their messages in the conversation, no one else's") {
            let model = await opened(world, conversation[2])
            for id in conversation.prefix(2) { await model.toggle(id) }
            #expect(model.pictureOffer(conversation[2]) == PictureSenderOffer(address: "bo@example.org", domain: "example.org"))
            let before = await world.commands("mail.allow_pictures").count
            model.alwaysAllowPictures(conversation[2], domain: false)
            await model.settled()
            let asked = await world.commands("mail.allow_pictures")
            #expect(asked.count == before + 1)
            #expect(asked.last?.params["message"] == conversation[2] && asked.last?.params["domain"] == nil)
            #expect(model.items.map(\.allowsRemote) == [true, false, true])
            #expect(await world.mail.pictureSenders.contains("bo@example.org"))
        }
        try await step("by domain, the domain is kept") {
            let model = await opened(world, shop)
            model.alwaysAllowPictures(shop, domain: true)
            await model.settled()
            #expect(await world.commands("mail.allow_pictures").last?.params["domain"] == "yes")
            #expect(model.items.last?.allowsRemote == true)
            #expect(await world.mail.pictureSenders.contains("shop.example"))
        }
        try await step("nothing is offered and nothing kept in Junk, in the Trash, or for content changed on the way") {
            let before = await world.commands("mail.allow_pictures").count
            for id in [shut[0], shut[1], unvouched] {
                let model = await opened(world, id)
                #expect(model.pictureOffer(id) == nil)
                #expect(model.items.last?.allowsRemote == false)
                model.alwaysAllowPictures(id, domain: false)
                await model.settled()
                #expect(model.items.last?.allowsRemote == false)
            }
            #expect(await world.commands("mail.allow_pictures").count == before)
        }
        try await step("Settings lists the senders by what is shown, shows a Unicode domain as the engine does, removes by key") {
            let model = PictureSendersModel(app: world.app)
            await model.load()
            for entry in model.senders { await model.remove(entry.sender) }
            for sender in ["xn--exmple-cua.se", "fabrik.example", "anna@example.org"] {
                try await world.app.client.allowPictures(sender: sender)
            }
            await model.load()
            #expect(model.senders.map(\.shown) == ["anna@example.org", "exämple.se", "fabrik.example"])
            #expect(model.senders.first { $0.shown == "exämple.se" }?.sender == "xn--exmple-cua.se")
            await model.remove("xn--exmple-cua.se")
            #expect(model.senders.map(\.sender) == ["anna@example.org", "fabrik.example"])
            #expect(await world.mail.pictureSenders.sorted() == ["anna@example.org", "fabrik.example"])
        }
        try await step("a list not read and a removal not made are told apart") {
            let model = PictureSendersModel(app: world.app)
            await model.load()
            #expect(model.failure == nil)
            await world.mail.fail("mail.forget_pictures")
            await model.remove("fabrik.example")
            #expect(model.failure == .remove)
            #expect(model.senders.map(\.sender).contains("fabrik.example"))
            await world.mail.fail("mail.picture_senders")
            await model.load()
            #expect(model.failure == .load)
            await world.mail.succeed("mail.picture_senders")
            await model.load()
            #expect(model.failure == nil)
        }
    }
}
