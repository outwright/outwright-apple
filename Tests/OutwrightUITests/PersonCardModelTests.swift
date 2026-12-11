// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

@MainActor @Suite struct PersonCardModelTests {
    /// Anna's and Home's books, one each.
    private func world() async throws -> ContactsWorld {
        try await ContactsWorld.make(books: [("Contacts", false)], home: [("Contacts", false)])
    }

    private func maja(_ contacts: ContactsWorld, _ name: String = "Maja", in book: String? = nil) async -> String {
        let fields = ContactFields(
            givenName: name, organization: "Ek AB", emails: [ContactEntry(label: "work", value: "maja@example.org")],
            phones: [ContactEntry(label: "mobile", value: "+46 70 000 00 00")])
        return await contacts.mail.changeContacts { $0.add(fields, in: book ?? contacts.books[0]) }
    }

    private func card(_ contacts: ContactsWorld, _ request: PersonRequest) async -> PersonCardModel {
        let model = PersonCardModel(app: contacts.app, request: request)
        await model.refresh()
        return model
    }

    @Test func addressOfContactOpensThatContact() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        let model = await card(contacts, PersonRequest(address: MailAddress(email: "Maja@Example.org")))
        #expect(model.contact?.id == id)
        #expect(model.name == "Maja")
        #expect(model.emails.map(\.value) == ["maja@example.org"])
        #expect(model.phones.count == 1)
        #expect(!model.canAddContact)
        let byID = await card(contacts, PersonRequest(contact: id))
        #expect(byID.contact?.id == id)
    }

    @Test func addressInTwoAccountsPrefersMessageAccount() async throws {
        let contacts = try await world()
        let first = await maja(contacts, "Aaa")
        let second = await maja(contacts, "Zzz", in: contacts.books[1])
        let address = MailAddress(email: "maja@example.org")
        let preferred = await card(contacts, PersonRequest(address: address, account: contacts.home))
        #expect(preferred.contact?.id == second)
        let plain = await card(contacts, PersonRequest(address: address))
        #expect(plain.contact?.id == first, "else the first by name")
    }

    @Test func unknownAddressGivesCardWithAddContact() async throws {
        let contacts = try await world()
        let model = await card(contacts, PersonRequest(address: MailAddress(name: "Stranger", email: "who@example.org")))
        #expect(model.contact == nil)
        #expect(model.name == "Stranger")
        #expect(model.emails.map(\.value) == ["who@example.org"])
        #expect(model.canAddContact)
    }

    @Test func contactInReadOnlyBookCannotBeEdited() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        #expect(await card(contacts, PersonRequest(contact: id)).canEdit)
        let anna = contacts.anna
        await contacts.mail.changeContacts { contacts in
            contacts.setBooks(contacts.books.map { book in
                var shut = book
                if book.account == anna { shut.readOnly = true }
                return shut
            })
        }
        #expect(await !card(contacts, PersonRequest(contact: id)).canEdit)
        #expect(await !card(contacts, PersonRequest(address: MailAddress(email: "who@example.org"))).canEdit,
            "no contact, nothing to edit")
    }

    @Test func latestMessagesAreThreeNewest() async throws {
        let contacts = try await world()
        for index in 1...5 {
            await contacts.mail.add(contacts.anna, subject: "m\(index)", from: "who@example.org")
        }
        await contacts.mail.add(contacts.anna, subject: "not theirs", from: "other@example.org")
        let model = await card(contacts, PersonRequest(address: MailAddress(email: "who@example.org")))
        #expect(model.latest.map(\.subject) == ["m5", "m4", "m3"])
        #expect(model.messages.count == 5)
    }

    @Test func cardListsTheFilesOfTheMailWithThePerson() async throws {
        let contacts = try await world()
        let old = await contacts.mail.add(contacts.anna, subject: "Bilagor", from: "maja@example.org")
        await contacts.mail.attach(old, name: "gammal.pdf", size: 11)
        let new = await contacts.mail.add(contacts.anna, subject: "Bilagor", from: "maja@example.org")
        await contacts.mail.attach(new, name: "ny.pdf", size: 11)
        let carl = await contacts.mail.add(contacts.anna, subject: "Bilagor", from: "carl@example.org")
        await contacts.mail.attach(carl, name: "carl.pdf")
        let model = await card(contacts, PersonRequest(address: MailAddress(email: "maja@example.org")))
        #expect(model.files.map(\.name) == ["ny.pdf", "gammal.pdf"])
        #expect(model.files.first?.size == 11)
    }

    @Test func cardFilesAreCappedAtFifty() async throws {
        let contacts = try await world()
        for index in 1...30 {
            let id = await contacts.mail.add(contacts.anna, subject: "f\(index)", from: "maja@example.org")
            await contacts.mail.attach(id, name: "a\(index).pdf")
            await contacts.mail.attach(id, name: "b\(index).pdf")
        }
        let model = await card(contacts, PersonRequest(address: MailAddress(email: "maja@example.org")))
        #expect(model.files.count == 50)
        #expect(model.files.first?.name == "a30.pdf")
    }

    @Test func cardListsEventsWithThePerson() async throws {
        let contacts = try await world()
        contacts.app.now = { calendarNow }
        let calendar = await contacts.mail.changeCalendar { $0.addCalendar("Work", account: contacts.anna) }
        func meeting(_ title: String, days: Double, attendees: [String] = [], organizer: String? = nil) async {
            var extra: [String: JSONValue] = ["attendees": .array(attendees.map { .object(["email": .string($0)]) })]
            if let organizer { extra["organizer"] = .object(["email": .string(organizer)]) }
            let fields = extra
            await contacts.mail.changeCalendar {
                $0.addEvent(title, calendar: calendar, start: calendarNow.addingTimeInterval(days * 86_400), extra: fields)
            }
        }
        await meeting("Planning", days: 2, attendees: ["anna@example.org", "Maja@Example.org"])
        await meeting("Review", days: 10, organizer: "maja@example.org")
        await meeting("Kickoff", days: -7, attendees: ["maja@example.org"])
        await meeting("Without her", days: 3, attendees: ["bo@example.org"])
        let model = await card(contacts, PersonRequest(address: MailAddress(name: "Maja", email: "maja@example.org")))
        #expect(model.events.map(\.title) == ["Planning", "Review", "Kickoff"], "the coming ones first, then the past")
        let asked = await contacts.world.commands("calendar.events").map { $0.params["people"] }
        #expect(asked == ["maja@example.org", "maja@example.org"], "a year before now, then a year after")
    }

    @Test func anEventAddedWhileTheCardIsOpenShows() async throws {
        let contacts = try await world()
        contacts.app.now = { calendarNow }
        let calendar = await contacts.mail.changeCalendar { $0.addCalendar("Work", account: contacts.anna) }
        let gate = SleepGate()
        let model = PersonCardModel(
            app: contacts.app, request: PersonRequest(address: MailAddress(email: "maja@example.org")), sleep: gate.sleep)
        let watching = Task { await model.observe() }
        defer {
            watching.cancel()
            gate.release()
        }
        await whenTrue { model.lookups > 0 }
        #expect(model.events.isEmpty)
        let id = await contacts.mail.changeCalendar {
            $0.addEvent("Planning", calendar: calendar, start: calendarNow.addingTimeInterval(86_400),
                extra: ["attendees": .array([.object(["email": .string("maja@example.org")])])])
        }
        await contacts.world.engine.broadcast("calendar", .object([
            "account": .string(contacts.anna), "added": .array([.string(id)]), "changed": .array([]), "removed": .array([]),
            "calendars": .array([.string(calendar)])
        ]))
        await gate.parked()
        gate.release()
        await whenTrue { !model.events.isEmpty }
        #expect(model.events.map(\.title) == ["Planning"])
    }

    /// A calendar change reads the card's events once and nothing else; a mail change reads its mail
    /// and no events.
    @Test func testPersonCardReadsOncePerCalendarChange() async throws {
        let contacts = try await world()
        contacts.app.now = { calendarNow }
        let calendar = await contacts.mail.changeCalendar { $0.addCalendar("Work", account: contacts.anna) }
        let gate = SleepGate()
        let model = PersonCardModel(
            app: contacts.app, request: PersonRequest(address: MailAddress(email: "maja@example.org")), sleep: gate.sleep)
        let watching = Task { await model.observe() }
        defer {
            watching.cancel()
            gate.release()
        }
        await whenTrue { model.lookups > 0 }
        func count(_ command: String) async -> Int { await contacts.world.commands(command).count }
        let perLookup = await count("calendar.events")
        let searches = await count("mail.search")
        #expect(perLookup > 0)
        let id = await contacts.mail.changeCalendar {
            $0.addEvent("Planning", calendar: calendar, start: calendarNow.addingTimeInterval(86_400),
                extra: ["attendees": .array([.object(["email": .string("maja@example.org")])])])
        }
        await contacts.world.engine.broadcast("calendar", .object([
            "account": .string(contacts.anna), "added": .array([.string(id)]), "changed": .array([]), "removed": .array([]),
            "calendars": .array([.string(calendar)])
        ]))
        await gate.parked()
        gate.release()
        await whenTrue { !model.events.isEmpty }
        #expect(!gate.isParked, "nothing more to look at")
        #expect(model.events.map(\.title) == ["Planning"])
        #expect(await count("calendar.events") == 2 * perLookup, "one read of the events")
        #expect(await count("mail.search") == searches, "no mail read for a calendar change")

        let mail = await contacts.mail.add(contacts.anna, subject: "fresh", from: "maja@example.org")
        let inbox = await contacts.mail.folder(contacts.anna, .inbox)
        await contacts.world.broadcast(MailBroadcast(account: contacts.anna, folder: inbox, added: [mail]))
        await gate.parked()
        gate.release()
        await whenTrue { !model.latest.isEmpty }
        #expect(model.latest.map(\.subject) == ["fresh"])
        #expect(await count("calendar.events") == 2 * perLookup, "no events read for a mail change")
    }

    @Test func cardRefreshesWhenMailArrives() async throws {
        let contacts = try await world()
        let gate = SleepGate()
        let model = PersonCardModel(
            app: contacts.app, request: PersonRequest(address: MailAddress(email: "who@example.org")), sleep: gate.sleep)
        let watching = Task { await model.observe() }
        defer {
            watching.cancel()
            gate.release()
        }
        await whenTrue { model.lookups > 0 }
        let id = await contacts.mail.add(contacts.anna, subject: "fresh", from: "who@example.org")
        let inbox = await contacts.mail.folder(contacts.anna, .inbox)
        await contacts.world.broadcast(MailBroadcast(account: contacts.anna, folder: inbox, added: [id]))
        await gate.parked()
        gate.release()
        await whenTrue { !model.latest.isEmpty }
        #expect(model.latest.map(\.subject) == ["fresh"])
    }

    /// A burst of mail while the card waits out its settle is one look, after it.
    @Test func aBurstOfMailIsLookedUpOnceItSettles() async throws {
        let contacts = try await world()
        let gate = SleepGate()
        let model = PersonCardModel(
            app: contacts.app, request: PersonRequest(address: MailAddress(email: "who@example.org")), sleep: gate.sleep)
        let watching = Task { await model.observe() }
        defer {
            watching.cancel()
            gate.release()
        }
        await whenTrue { model.lookups > 0 }
        let inbox = await contacts.mail.folder(contacts.anna, .inbox)
        let before = model.lookups
        for index in 1...20 {
            let id = await contacts.mail.add(contacts.anna, subject: "burst \(index)", from: "who@example.org")
            await contacts.world.broadcast(MailBroadcast(account: contacts.anna, folder: inbox, added: [id]))
            if index == 1 { await gate.parked() }
        }
        gate.release()
        await whenTrue { model.lookups > before }
        #expect(model.latest.first?.subject == "burst 20")
        #expect(model.lookups - before == 1, "one look for the whole burst")
    }

    @Test func applyAgainAndDiscardResolveConflict() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        await contacts.mail.changeContacts { contacts in
            contacts.change(id) { contact in
                contact.fields.familyName = "Server"
                contact.conflict = ContactFields(givenName: "Maja", familyName: "Mine2")
            }
        }
        let model = await card(contacts, PersonRequest(contact: id))
        #expect(model.conflict?.familyName == "Mine2")
        #expect(model.name == "Maja Server")
        try await model.applyAgain()
        #expect(model.conflict == nil)
        #expect(model.name == "Maja Mine2")

        let other = await maja(contacts, "Bo")
        await contacts.mail.changeContacts { contacts in
            contacts.change(other) { $0.conflict = ContactFields(givenName: "Bo", familyName: "Mine") }
        }
        let second = await card(contacts, PersonRequest(contact: other))
        try await second.discard()
        #expect(second.conflict == nil)
        #expect(second.name == "Bo")
        #expect(await contacts.world.commands("contacts.resolve").map { $0.params["keep"] } == ["mine", "theirs"])
    }

    @Test func discardingAFailedChangeOnTheCardEndsIt() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        await contacts.mail.changeContacts { contacts in
            contacts.change(id) { contact in
                contact.fields.familyName = "Own"
                contact.changeFailed = true
            }
        }
        let model = await card(contacts, PersonRequest(contact: id))
        #expect(model.changeFailed)
        try await model.discardFailedChange()
        #expect(!model.changeFailed)
        #expect(model.name == "Maja")
    }

    @Test func aRefusedPhotoOnTheCardCanBeTriedAgain() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        await contacts.mail.changeContacts { contacts in
            contacts.change(id) { contact in
                contact.changeFailed = true
                contact.photoFailed = true
            }
        }
        let model = await card(contacts, PersonRequest(contact: id))
        #expect(model.changeFailed && model.photoFailed)
        try await model.retryPhoto()
        #expect(!model.changeFailed && !model.photoFailed)
    }

    @Test func aRefusedActionThrows() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        await contacts.mail.changeContacts { $0.failing["contacts.retry_photo"] = "server_failed" }
        let model = await card(contacts, PersonRequest(contact: id))
        await #expect(throws: ClientError.self) { try await model.retryPhoto() }
    }

    /// A pull on a contact's card syncs that account's contacts on the engine, and shows what came.
    @Test func aPullOnTheCardBringsTheServersChange() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        let model = await card(contacts, PersonRequest(contact: id))
        #expect(model.name == "Maja")
        await contacts.mail.whenRefreshed {
            await contacts.mail.changeContacts { $0.change(id) { $0.fields.familyName = "Ek" } }
        }
        await model.pull()
        #expect(model.name == "Maja Ek")
        let refresh = try #require(await contacts.world.commands("sync.refresh").last)
        #expect(refresh.params == ["area": "contacts", "account": contacts.anna])
    }

    @Test func editFromAPaneOpensAtOnce() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        let app = contacts.app
        app.afterCard { app.contactEditor = ContactEditorRequest(editing: id) }
        #expect(app.contactEditor?.editing == id, "no card sheet in front: the editor opens now")
        app.contactEditor = nil
        app.openPending()
        #expect(app.contactEditor == nil, "nothing was left waiting")
    }

    @Test func editFromASheetWaitsForItToClose() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        let app = contacts.app
        app.personToShow = PersonRequest(contact: id)
        app.afterCard { app.contactEditor = ContactEditorRequest(editing: id) }
        #expect(app.personToShow == nil, "the card sheet closes")
        #expect(app.contactEditor == nil, "the editor waits for it")
        app.openPending()
        #expect(app.contactEditor?.editing == id)
    }

    @Test func aSecondTapWhileTheSheetGoesWaitsToo() async throws {
        let contacts = try await world()
        let id = await maja(contacts)
        let app = contacts.app
        app.personToShow = PersonRequest(contact: id)
        app.afterCard { app.contactEditor = ContactEditorRequest(editing: id) }
        app.afterCard { app.compose(.to(MailAddress(email: "maja@example.org"))) }
        #expect(app.composeRequest == nil && app.contactEditor == nil, "the sheet is still going")
        app.openPending()
        #expect(app.composeRequest != nil, "the last tap opens")
        #expect(app.contactEditor == nil, "the earlier one was replaced")
    }

    @Test func dialUrlsKeepOnlyDialCharacters() {
        #expect(PersonCardModel.url("tel", "+46 (70) 100-20 30")?.absoluteString == "tel:+46701002030")
        #expect(PersonCardModel.url("sms", "070 1<script>2")?.absoluteString == "sms:07012")
        #expect(PersonCardModel.url("tel", "call me") == nil)
        #expect(PersonCardModel.url("tel", "+++ ,;") == nil)
        let long = PersonCardModel.url("tel", String(repeating: "1", count: 500))
        #expect(long?.absoluteString.count == 4 + 64)
    }

    @Test func mailButtonOpensComposeToAddress() async throws {
        let contacts = try await world()
        _ = await maja(contacts)
        let app = contacts.app
        let model = await card(contacts, PersonRequest(address: MailAddress(email: "maja@example.org")))
        app.personToShow = PersonRequest(address: MailAddress(email: "maja@example.org"))
        model.mail()
        #expect(app.composeRequest == nil, "waits for the card sheet to close")
        app.openPending()
        #expect(app.composeRequest?.kind == .to(MailAddress(name: "Maja", email: "maja@example.org")))
        let bare = await card(contacts, PersonRequest(contact: "c9999"))
        app.composeRequest = nil
        bare.mail()
        app.openPending()
        #expect(app.composeRequest == nil, "nothing to write to")
    }
}
