// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// A person's card, as the owner opens it from an address or a contact: who it finds, the mail,
/// files and meetings with them, kept current by the engine's changes and read once for a burst,
/// a conflict, a failed change and a pull, and what its buttons ask the app to open. Anna's and
/// Home's books, one each.
@MainActor @Suite struct PersonCardScenarioTests {
    private func maja(_ contacts: ContactsWorld, _ name: String = "Maja", in book: String? = nil) async -> String {
        let fields = ContactFields(
            givenName: name, organization: "Ek AB", emails: [ContactEntry(label: "work", value: "maja@example.org")],
            phones: [ContactEntry(label: "mobile", value: "+46 70 000 00 00")])
        return await contacts.mail.changeContacts { $0.add(fields, in: book ?? contacts.books[0]) }
    }

    private func card(_ contacts: ContactsWorld, _ request: PersonRequest, fileLimit: Int = 50) async -> PersonCardModel {
        let model = PersonCardModel(app: contacts.app, request: request, fileLimit: fileLimit)
        await model.refresh()
        return model
    }

    @Test(.scenario) func aCardThroughAnOwnersSession() async throws {
        let contacts = try await ContactsWorld.make(books: [("Contacts", false)], home: [("Contacts", false)])
        defer { contacts.world.close() }
        contacts.app.now = { calendarNow }
        let calendar = await contacts.mail.changeCalendar { $0.addCalendar("Work", account: contacts.anna) }
        let majaID = await maja(contacts)

        try await step("an address of a contact opens that contact, and an unknown one a card with Add contact") {
            let byAddress = await card(contacts, PersonRequest(address: MailAddress(email: "Maja@Example.org")))
            #expect(byAddress.contact?.id == majaID && byAddress.name == "Maja" && !byAddress.canAddContact)
            #expect(byAddress.emails.map(\.value) == ["maja@example.org"] && byAddress.phones.count == 1)
            #expect(await card(contacts, PersonRequest(contact: majaID)).contact?.id == majaID)
            let stranger = await card(contacts, PersonRequest(address: MailAddress(name: "Stranger", email: "who@example.org")))
            #expect(stranger.contact == nil && stranger.name == "Stranger" && stranger.canAddContact)
            #expect(stranger.emails.map(\.value) == ["who@example.org"])
        }
        try await step("an address in two accounts prefers the message's account, else the first by name") {
            let zzz = await maja(contacts, "Zzz", in: contacts.books[1])
            let address = MailAddress(email: "maja@example.org")
            #expect(await card(contacts, PersonRequest(address: address, account: contacts.home)).contact?.id == zzz)
            #expect(await card(contacts, PersonRequest(address: address)).contact?.id == majaID, "else the first by name")
            await contacts.mail.changeContacts { $0.remove(zzz) }
        }
        try await step("the latest messages are the three newest from the person, and more are kept beside them") {
            for index in 1...4 { await contacts.mail.add(contacts.anna, subject: "m\(index)", from: "who@example.org") }
            await contacts.mail.add(contacts.anna, subject: "not theirs", from: "other@example.org")
            let model = await card(contacts, PersonRequest(address: MailAddress(email: "who@example.org")))
            #expect(model.latest.map(\.subject) == ["m4", "m3", "m2"] && model.messages.count == 4)
        }
        try await step("the files of the mail with the person are listed newest first, at most the limit") {
            let old = await contacts.mail.add(contacts.anna, subject: "Bilagor", from: "maja@example.org")
            await contacts.mail.attach(old, name: "gammal.pdf", size: 11)
            let new = await contacts.mail.add(contacts.anna, subject: "Bilagor", from: "maja@example.org")
            await contacts.mail.attach(new, name: "ny.pdf", size: 11)
            let carl = await contacts.mail.add(contacts.anna, subject: "Bilagor", from: "carl@example.org")
            await contacts.mail.attach(carl, name: "carl.pdf")
            let model = await card(contacts, PersonRequest(address: MailAddress(email: "maja@example.org")))
            #expect(model.files.map(\.name) == ["ny.pdf", "gammal.pdf"] && model.files.first?.size == 11)
            for index in 1...3 {
                let id = await contacts.mail.add(contacts.anna, subject: "f\(index)", from: "lots@example.org")
                await contacts.mail.attach(id, name: "a\(index).pdf")
                await contacts.mail.attach(id, name: "b\(index).pdf")
            }
            let capped = await card(contacts, PersonRequest(address: MailAddress(email: "lots@example.org")), fileLimit: 4)
            #expect(capped.files.count == 4 && capped.files.first?.name == "a3.pdf")
        }
        try await step("the meetings with the person are the coming ones first, then the past, read a year either way") {
            func meeting(_ title: String, days: Double, attendees: [String] = [], organizer: String? = nil) async {
                var extra: [String: JSONValue] = ["attendees": .array(attendees.map { .object(["email": .string($0)]) })]
                if let organizer { extra["organizer"] = .object(["email": .string(organizer)]) }
                let fields = extra
                await contacts.mail.changeCalendar {
                    $0.addEvent(title, calendar: calendar, start: calendarNow.addingTimeInterval(days * 86_400), extra: fields)
                }
            }
            await meeting("Planning", days: 2, attendees: ["anna@example.org", "Eva@Example.org"])
            await meeting("Review", days: 10, organizer: "eva@example.org")
            await meeting("Kickoff", days: -7, attendees: ["eva@example.org"])
            await meeting("Without her", days: 3, attendees: ["bo@example.org"])
            let before = await contacts.world.commands("calendar.events").count
            let model = await card(contacts, PersonRequest(address: MailAddress(name: "Eva", email: "eva@example.org")))
            #expect(model.events.map(\.title) == ["Planning", "Review", "Kickoff"])
            let asked = await contacts.world.commands("calendar.events").dropFirst(before).map { $0.params["people"] }
            #expect(asked == ["eva@example.org", "eva@example.org"], "a year before now, then a year after")
        }
        try await step("a calendar change reads the card's events once and no mail, a mail change its mail and no events, a burst once") {
            func count(_ command: String) async -> Int { await contacts.world.commands(command).count }
            let base = await count("calendar.events")
            let gate = SleepGate()
            let model = PersonCardModel(
                app: contacts.app, request: PersonRequest(address: MailAddress(email: "nina@example.org")), sleep: gate.sleep)
            let watching = Task { await model.observe() }
            defer {
                watching.cancel()
                gate.open()
            }
            try await waitUntil("the first look") { model.lookups > 0 }
            let perLookup = await count("calendar.events") - base
            let searches = await count("mail.search")
            let id = await contacts.mail.changeCalendar {
                $0.addEvent("Planning", calendar: calendar, start: calendarNow.addingTimeInterval(86_400),
                    extra: ["attendees": .array([.object(["email": .string("nina@example.org")])])])
            }
            await contacts.world.engine.broadcast("calendar", .object([
                "account": .string(contacts.anna), "added": .array([.string(id)]), "changed": .array([]),
                "removed": .array([]), "calendars": .array([.string(calendar)])
            ]))
            try await waitUntil("the settle waited out") { gate.isParked }
            gate.release()
            try await waitUntil("the event shown") { !model.events.isEmpty }
            #expect(model.events.map(\.title) == ["Planning"])
            #expect(await count("calendar.events") == base + 2 * perLookup, "one read of the events")
            #expect(await count("mail.search") == searches, "no mail read for a calendar change")

            let inbox = await contacts.mail.folder(contacts.anna, .inbox)
            let mail = await contacts.mail.add(contacts.anna, subject: "fresh", from: "nina@example.org")
            await contacts.world.broadcast(MailBroadcast(account: contacts.anna, folder: inbox, added: [mail]))
            try await waitUntil("the settle waited out") { gate.isParked }
            gate.release()
            try await waitUntil("the mail shown") { !model.latest.isEmpty }
            #expect(model.latest.map(\.subject) == ["fresh"])
            #expect(await count("calendar.events") == base + 2 * perLookup, "no events read for a mail change")

            let before = model.lookups
            for index in 1...6 {
                let burst = await contacts.mail.add(contacts.anna, subject: "burst \(index)", from: "nina@example.org")
                await contacts.world.broadcast(MailBroadcast(account: contacts.anna, folder: inbox, added: [burst]))
                if index == 1 { try await waitUntil("the settle waited out") { gate.isParked } }
            }
            gate.release()
            try await waitUntil("the burst looked at") { model.lookups > before }
            #expect(model.latest.first?.subject == "burst 6")
            #expect(model.lookups - before == 1, "one look for the whole burst")
        }
        try await step("a conflict is applied again or discarded, and a failed change is discarded from the card") {
            let first = await maja(contacts, "Ann")
            await contacts.mail.changeContacts { contacts in
                contacts.change(first) { contact in
                    contact.fields.familyName = "Server"
                    contact.conflict = ContactFields(givenName: "Ann", familyName: "Mine2")
                }
            }
            let model = await card(contacts, PersonRequest(contact: first))
            #expect(model.conflict?.familyName == "Mine2" && model.name == "Ann Server")
            try await model.applyAgain()
            #expect(model.conflict == nil && model.name == "Ann Mine2")
            let other = await maja(contacts, "Bo")
            await contacts.mail.changeContacts { $0.change(other) { $0.conflict = ContactFields(givenName: "Bo", familyName: "Mine") } }
            let second = await card(contacts, PersonRequest(contact: other))
            try await second.discard()
            #expect(second.conflict == nil && second.name == "Bo")
            #expect(await contacts.world.commands("contacts.resolve").map { $0.params["keep"] } == ["mine", "theirs"])
            let failed = await maja(contacts, "Cy")
            await contacts.mail.changeContacts { contacts in
                contacts.change(failed) { contact in
                    contact.fields.familyName = "Own"
                    contact.changeFailed = true
                }
            }
            let third = await card(contacts, PersonRequest(contact: failed))
            #expect(third.changeFailed)
            try await third.discardFailedChange()
            #expect(!third.changeFailed && third.name == "Cy")
        }
        try await step("a refused photo can be tried again, and a refused action throws") {
            let id = await maja(contacts, "Dee")
            await contacts.mail.changeContacts { $0.change(id) { contact in
                contact.changeFailed = true
                contact.photoFailed = true
            } }
            let model = await card(contacts, PersonRequest(contact: id))
            #expect(model.changeFailed && model.photoFailed)
            try await model.retryPhoto()
            #expect(!model.changeFailed && !model.photoFailed)
            await contacts.mail.changeContacts { $0.failing["contacts.retry_photo"] = "server_failed" }
            await #expect(throws: ClientError.self) { try await model.retryPhoto() }
            await contacts.mail.changeContacts { $0.failing = [:] }
        }
        try await step("a pull on the card syncs that account's contacts and shows what came") {
            let id = await maja(contacts, "Eli")
            let model = await card(contacts, PersonRequest(contact: id))
            #expect(model.name == "Eli")
            await contacts.mail.whenRefreshed {
                await contacts.mail.changeContacts { $0.change(id) { $0.fields.familyName = "Ek" } }
            }
            await model.pull()
            #expect(model.name == "Eli Ek")
            let refresh = try #require(await contacts.world.commands("sync.refresh").last)
            #expect(refresh.params == ["area": "contacts", "account": contacts.anna])
        }
        try await step("an edit from a pane opens at once, from a sheet once it has closed, and the last tap wins") {
            let app = contacts.app
            app.afterCard { app.contactEditor = ContactEditorRequest(editing: majaID) }
            #expect(app.contactEditor?.editing == majaID, "no card sheet in front: the editor opens now")
            app.contactEditor = nil
            app.openPending()
            #expect(app.contactEditor == nil, "nothing was left waiting")
            app.personToShow = PersonRequest(contact: majaID)
            app.afterCard { app.contactEditor = ContactEditorRequest(editing: majaID) }
            #expect(app.personToShow == nil && app.contactEditor == nil, "the card closes, the editor waits")
            app.openPending()
            #expect(app.contactEditor?.editing == majaID)
            app.contactEditor = nil
            app.personToShow = PersonRequest(contact: majaID)
            app.afterCard { app.contactEditor = ContactEditorRequest(editing: majaID) }
            app.afterCard { app.compose(.to(MailAddress(email: "maja@example.org"))) }
            #expect(app.composeRequest == nil && app.contactEditor == nil, "the sheet is still going")
            app.openPending()
            #expect(app.composeRequest != nil && app.contactEditor == nil, "the last tap opens, the earlier was replaced")
            app.composeRequest = nil
        }
        try await step("dial links keep only dialling characters, and the mail button writes to the address once the card has closed") {
            #expect(PersonCardModel.url("tel", "+46 (70) 100-20 30")?.absoluteString == "tel:+46701002030")
            #expect(PersonCardModel.url("sms", "070 1<script>2")?.absoluteString == "sms:07012")
            #expect(PersonCardModel.url("tel", "call me") == nil && PersonCardModel.url("tel", "+++ ,;") == nil)
            #expect(PersonCardModel.url("tel", String(repeating: "1", count: 500))?.absoluteString.count == 4 + 64)
            let app = contacts.app
            let model = await card(contacts, PersonRequest(address: MailAddress(email: "maja@example.org")))
            app.personToShow = PersonRequest(address: MailAddress(email: "maja@example.org"))
            model.mail()
            #expect(app.composeRequest == nil, "waits for the card sheet to close")
            app.openPending()
            #expect(app.composeRequest?.kind == .to(MailAddress(name: model.name, email: "maja@example.org")))
            let bare = await card(contacts, PersonRequest(contact: "c9999"))
            app.composeRequest = nil
            bare.mail()
            app.openPending()
            #expect(app.composeRequest == nil, "nothing to write to")
        }
        try await step("a contact in a read-only book cannot be edited, and an address with no contact has nothing to edit") {
            #expect(await card(contacts, PersonRequest(contact: majaID)).canEdit)
            let anna = contacts.anna
            await contacts.mail.changeContacts { contacts in
                contacts.setBooks(contacts.books.map { book in
                    var shut = book
                    if book.account == anna { shut.readOnly = true }
                    return shut
                })
            }
            #expect(await !card(contacts, PersonRequest(contact: majaID)).canEdit)
            #expect(await !card(contacts, PersonRequest(address: MailAddress(email: "nobody@example.org"))).canEdit)
        }
    }
}
