// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if canImport(Contacts)
import Contacts
#endif
import Foundation
import OutwrightClient
import OutwrightClientFakes
import OutwrightHandover
import Testing

@testable import OutwrightUI

/// One account, Anna's, with one address book, on the scripted engine, the phone's copy kept in
/// memory.
@MainActor
private struct PhoneWorld {
    let contacts: ContactsWorld
    let phone: FakePhone
    let records: PhoneExportRecords
    /// Anna's account, by the engine's id.
    var stored: String { contacts.anna }

    var app: AppModel { contacts.app }
    var book: String { contacts.books[0] }
    var address: String { "anna@example.org" }

    static func make(phone: FakePhone = FakePhone(), saving: Bool = true) async throws -> PhoneWorld {
        let records = PhoneExportRecords()
        if saving { records.setSaves(true, "anna@example.org") }
        let contacts = try await ContactsWorld.make(books: [("Contacts", false)], home: [], phone: phone, records: records)
        return PhoneWorld(contacts: contacts, phone: phone, records: records)
    }

    @discardableResult
    func add(_ name: String, photo: Data? = nil) async -> String {
        await contacts.add(name, in: book, photo: photo)
    }

    func export() async throws(PhoneContactsError) {
        try await app.exportToPhone(address)
    }

    func turn(_ isOn: Bool) {
        records.setSaves(isOn, address)
    }

    func names() -> Set<String> { Set(phone.entries.values.map(\.name)) }

    func changed(_ id: String, _ family: String) async {
        await contacts.mail.changeContacts { $0.change(id) { $0.fields.familyName = family } }
    }
}

/// The owner's contacts kept in the iPhone's Contacts app: switched on and off for an account, kept
/// current by the engine's changes, never touching the owner's own contacts or groups, and taken
/// away with the account. The phone is in memory.
@MainActor @Suite struct PhoneContactsScenarioTests {
    @Test(.scenario) func anAccountsContactsOnThePhone() async throws {
        let mine = FakePhone.Entry(name: "Owner's own")
        let world = try await PhoneWorld.make(phone: FakePhone(ownContacts: ["own-1": mine]), saving: false)
        defer { world.contacts.world.close() }
        let ann = await world.add("Ann")
        let bo = await world.add("Bo")
        var cy = ""

        try await step("access refused at the question, or taken back when saving, leaves the export off") {
            world.phone.change { $0.grants = false }
            await #expect(throws: AccountSettingsError.contactsDenied) {
                try await world.app.settings.setSavesContactsToPhone(true, for: world.stored)
            }
            #expect(!world.app.savesContactsToPhone(world.address) && world.phone.entries == ["own-1": mine])
            world.phone.change { $0.grants = true; $0.denied = true }
            await #expect(throws: AccountSettingsError.contactsDenied) {
                try await world.app.settings.setSavesContactsToPhone(true, for: world.stored)
            }
            #expect(!world.app.savesContactsToPhone(world.address))
            world.phone.change { $0.denied = false }
        }
        try await step("an account not saving to the phone exports nothing") {
            try await world.export()
            #expect(world.phone.entries == ["own-1": mine] && world.phone.groupNames.isEmpty)
        }
        try await step("switched on, the account's contacts are written to a group of their own beside the owner's") {
            try await world.app.settings.setSavesContactsToPhone(true, for: world.stored)
            #expect(world.names() == ["Owner's own", "Ann", "Bo"] && world.app.savesContactsToPhone(world.address))
            #expect(world.phone.members(named: "anna@example.org").count == 2)
        }
        try await step("the engine's broadcast of a changed or added contact is followed with nothing asked of the owner") {
            await world.changed(ann, "Ek")
            await world.contacts.world.broadcastContacts(world.contacts.anna, changed: [ann])
            try await waitUntil("Ann Ek written") { world.names().contains("Ann Ek") }
            cy = await world.add("Cy")
            await world.contacts.world.broadcastContacts(world.contacts.anna, added: [cy])
            try await waitUntil("Cy written") { world.names().contains("Cy") }
            #expect(world.records.exports(world.address)[cy] != nil)
        }
        try await step("a contact deleted goes from the phone and the owner's own stays") {
            await world.contacts.mail.changeContacts { $0.remove(bo) }
            try await world.export()
            #expect(world.names() == ["Owner's own", "Ann Ek", "Cy"])
            #expect(world.records.exports(world.address)[bo] == nil)
        }
        try await step("a broadcast naming one contact reads that contact and its picture, whatever the book holds") {
            let photo = SyntheticImage.png(width: 4, height: 4)
            var made: [String] = []
            for index in 0..<5 { made.append(await world.add("P\(index)", photo: photo)) }
            let ids = made
            try await world.export()
            #expect(world.phone.entries.count == 8)
            let gets = await world.contacts.world.commands("contacts.get").count
            let photos = await world.contacts.world.commands("contacts.photo").count
            await world.changed(ids[2], "Ek")
            await world.contacts.world.broadcastContacts(world.contacts.anna, changed: [ids[2]])
            try await waitUntil("P2 written") { world.names().contains("P2 Ek") }
            await world.app.phoneExport?.settle()
            #expect(await world.contacts.world.commands("contacts.get").count - gets <= 1)
            #expect(await world.contacts.world.commands("contacts.photo").count - photos <= 1)
            await world.contacts.mail.changeContacts { $0.remove(ids[3]) }
            await world.contacts.world.broadcastContacts(world.contacts.anna, removed: [ids[3]])
            try await waitUntil("P3 gone") { world.phone.entries.count == 7 }
            #expect(world.records.exports(world.address)[ids[3]] == nil)
        }
        try await step("after the group went, a change writes every contact again, and so does a broadcast cut short") {
            world.phone.change { $0.groups = [:] }
            await world.changed(ann, "Ekh")
            await world.contacts.world.broadcastContacts(world.contacts.anna, changed: [ann])
            try await waitUntil("every contact back in a group") { world.phone.members(named: "anna@example.org").count == 6 }
            #expect(world.names().contains("Ann Ekh") && world.phone.entries.count == 7)
            await world.changed(ann, "Ek")
            await world.changed(cy, "Z")
            await world.contacts.world.engine.broadcast("contacts", .object([
                "account": .string(world.contacts.anna), "added": .array([]), "changed": .array([.string(ann)]),
                "removed": .array([]), "more": .bool(true)
            ]))
            try await waitUntil("both changes written") { world.names().contains("Ann Ek") && world.phone.entries.values.contains { $0.name.hasSuffix(" Z") } }
        }
        try await step("many broadcasts while an export runs make one more export, not one each") {
            let change = try JSONDecoder().decode(EngineEvent.self, from: Data(
                #"{"protocol":1,"type":"contacts","payload":{"account":"\#(world.contacts.anna)","added":[],"changed":["\#(ann)"],"removed":[]}}"#.utf8))
            let before = await world.contacts.world.commands("contacts.get").count
            await world.contacts.mail.hold("contacts.get")
            for _ in 0..<10 { world.app.engineBroadcast(change) }
            try await world.contacts.mail.whenHeld("contacts.get")
            await world.contacts.mail.release("contacts.get")
            await world.app.phoneExport?.settle()
            let lists = await world.contacts.world.commands("contacts.get").count - before
            #expect(lists >= 1 && lists <= 2)
        }
        try await step("a contact taken out of its group, or its group deleted, is put back and never made twice") {
            let onPhone = try #require(world.records.exports(world.address)[ann])
            let count = world.phone.entries.count
            world.phone.change { state in for key in state.groups.keys { state.groups[key]?.members.remove(onPhone) } }
            try await world.export()
            #expect(world.phone.members(named: "anna@example.org").contains(onPhone))
            world.phone.change { $0.groups = [:] }
            try await world.export()
            #expect(world.phone.members(named: "anna@example.org").contains(onPhone) && world.phone.entries.count == count)
        }
        try await step("a contact the phone refused is tried again by the next export, and a refusal of access is told once") {
            let export = try #require(world.app.phoneExport)
            let client = world.app.client
            world.phone.change { $0.refusing = ["Ann Ex"] }
            await world.changed(ann, "Ex")
            await export.follow(world.address, account: world.contacts.anna, engine: client, scope: .named([ann]))
            #expect(export.problems[world.address] == .failed)
            world.phone.change { $0.refusing = [] }
            await world.changed(cy, "Y")
            await export.follow(world.address, account: world.contacts.anna, engine: client, scope: .named([cy]))
            #expect(world.names().contains("Ann Ex") && export.problems[world.address] == nil)
            let count = world.records.exports(world.address).count
            world.phone.change { $0.denied = true }
            await export.follow(world.address, account: world.contacts.anna, engine: client)
            #expect(export.problems[world.address] == .denied)
            await export.follow(world.address, account: world.contacts.anna, engine: client)
            #expect(export.problems[world.address] == nil, "told once")
            await #expect(throws: PhoneContactsError.denied) { try await world.export() }
            #expect(world.records.exports(world.address).count == count)
            world.phone.change { $0.denied = false }
        }
        try await step("switched off, only what was exported goes, and the owner's own group survives") {
            let onPhone = try #require(world.records.exports(world.address)[ann])
            world.phone.change { $0.groups["family"] = ("Family", [onPhone]) }
            try await world.app.settings.setSavesContactsToPhone(false, for: world.stored)
            #expect(world.phone.entries == ["own-1": mine] && world.phone.groupNames == ["Family"])
            #expect(!world.app.savesContactsToPhone(world.address) && world.records.exports(world.address).isEmpty)
            #expect(world.records.group(world.address) == nil)
        }
        try await step("an account turned off on this device leaves the phone, its choice kept, and comes back when on") {
            try await world.app.settings.setSavesContactsToPhone(true, for: world.stored)
            let count = world.phone.entries.count
            #expect(count > 1)
            try await world.app.settings.setAccountOff(world.stored, off: true)
            #expect(world.phone.entries == ["own-1": mine])
            try await world.app.settings.setAccountOff(world.stored, off: false)
            #expect(world.phone.entries.count == count)
        }
        try await step("removing an account counts its unsent contact changes and turning contacts on looks for its addresses") {
            await world.contacts.mail.changeContacts { $0.pending[world.contacts.anna] = 2 }
            #expect(await world.app.settings.unsentWork(of: world.stored) == UnsentWork(changes: 2, messages: 0))
            await world.contacts.mail.changeContacts { $0.pending = [:] }
            try await world.app.settings.setDAVOn(.contacts, true, for: world.stored)
            try await world.app.settings.setDAVOn(.calendars, true, for: world.stored)
            #expect(await world.contacts.mail.changeContacts { $0.lookups } == [world.contacts.anna, world.contacts.anna])
        }
        try await step("removing the account takes its copy off the phone and its records") {
            try await world.app.settings.removeAccount(world.stored)
            #expect(world.phone.entries == ["own-1": mine] && world.records.addresses().isEmpty)
        }
    }

    @Test(.scenario) func copiesAlreadyOnThePhoneAreAdoptedNotMadeTwice() async throws {
        let annOnPhone = FakePhone.Entry(name: "Ann", email: "ann@example.org")
        let zed = FakePhone.Entry(name: "Zed", email: "zed@example.org")
        let namesake = FakePhone.Entry(name: "Bo", email: "other@example.org")
        let world = try await PhoneWorld.make(phone: FakePhone(
            ownContacts: ["old-ann": annOnPhone, "zed": zed, "namesake": namesake],
            ownGroups: ["old": ("anna@example.org", ["old-ann", "zed", "namesake"])]), saving: false)
        defer { world.contacts.world.close() }
        let ann = await world.add("Ann")
        let bo = await world.add("Bo")

        try await step("a group found by name is adopted with the members that match, and switching off leaves the others") {
            world.turn(true)
            try await world.export()
            let exported = world.records.exports(world.address)
            #expect(exported[ann] == "old-ann" && exported[bo].map { $0 != "namesake" } == true)
            #expect(world.phone.entries.count == 4 && world.records.group(world.address) == "old")
            world.turn(false)
            try await world.export()
            #expect(world.phone.entries == ["zed": zed, "namesake": namesake])
            #expect(world.phone.members(named: "anna@example.org") == ["zed", "namesake"])
        }
        try await step("an adoption never claims another account's copy") {
            let copy = FakePhone.Entry(name: "Ann", email: "ann@example.org")
            world.phone.change { state in
                state.entries["home-ann"] = copy
                state.groups["old"]?.members.insert("home-ann")
            }
            world.records.setExport("home-ann", for: "c999", "home@example.org")
            world.turn(true)
            try await world.export()
            #expect(world.records.exports(world.address)[ann].map { $0 != "home-ann" } == true)
            #expect(world.phone.entries["home-ann"] == copy)
        }
    }

    @Test(.scenario) func contactsHandedOverByAnUpgrade() async throws {
        let mine = FakePhone.Entry(name: "Owner's own")
        let phone = FakePhone(
            ownContacts: [
                "own-1": mine, "old-ann": FakePhone.Entry(name: "Ann Ek", email: "ann@example.org"),
                "old-bo": FakePhone.Entry(name: "Bo Ek", email: "bo@example.org"),
                "old-gone": FakePhone.Entry(name: "Gone", email: "gone@example.org")
            ],
            ownGroups: ["old-group": ("anna@example.org", ["old-ann", "old-bo", "old-gone"])])
        let world = try await PhoneWorld.make(phone: phone, saving: false)
        defer { world.contacts.world.close() }
        world.records.takeHandover([
            OldPhoneContacts(
                address: "Anna@example.org", saves: true, group: "old-group", identifiers: ["old-ann", "old-bo", "old-gone"])
        ])
        func email(_ id: String, _ given: String, _ address: String) async {
            await world.contacts.mail.changeContacts { contacts in
                contacts.change(id) { $0.fields = ContactFields(givenName: given, familyName: "Ek", emails: [ContactEntry(value: address)]) }
            }
        }

        try await step("the contacts the old engine made wait while the engine has none of the account's") {
            #expect(world.app.savesContactsToPhone(world.address))
            try await world.export()
            #expect(world.phone.entries.count == 4)
        }
        try await step("while the account's contacts sync has not ended none is adopted or removed") {
            let ann = await world.add("Ann")
            await email(ann, "Ann", "ann@example.org")
            await world.contacts.mail.fail("sync.refresh", code: "offline")
            try? await world.export()
            #expect(world.phone.entries["old-bo"] != nil, "Bo's copy waits: Bo's contact may not be here yet")
            #expect(world.records.handed(world.address) == ["old-ann", "old-bo", "old-gone"])
            await world.contacts.mail.succeed("sync.refresh")
        }
        try await step("once it has ended a copy of a contact is adopted and written over, the others are removed, the owner's stays") {
            let bo = await world.add("Bo")
            await email(bo, "Bo", "bo@example.org")
            try await world.export()
            let exported = world.records.exports(world.address)
            #expect(Set(exported.values) == ["old-ann", "old-bo"])
            #expect(world.phone.entries["old-gone"] == nil && world.phone.entries["own-1"] == mine)
            #expect(world.records.handed(world.address).isEmpty && world.records.group(world.address) == "old-group")
            let refreshes = await world.contacts.world.commands("sync.refresh")
            #expect(refreshes.last?.params == ["area": "contacts", "account": world.stored])
        }
        try await step("an account the engine no longer has loses its export") {
            let gone = world.contacts.anna
            await world.contacts.mail.changeContacts { $0.setBooks($0.books.filter { $0.account != gone }) }
            await world.contacts.mail.removeAccount(gone)
            await world.app.reloadEngineAccounts()
            await world.app.followPhoneExports()
            #expect(world.phone.entries == ["own-1": mine] && world.phone.groupNames.isEmpty)
            #expect(world.records.addresses().isEmpty)
        }
    }

    @Test(.scenario) func theRecordsAndThePlanAndTheWayContactsAreWritten() throws {
        let kept = PhoneContact(id: "c1", details: ContactFields(givenName: "Ann"))
        let added = PhoneContact(id: "c3", details: ContactFields(givenName: "Cia"))
        let plan = PhoneExportPlan.plan(exported: ["c1": "phone-1", "c2": "phone-2"], wanted: [kept, added])
        #expect(plan.upsert.map(\.0) == [kept, added] && plan.upsert.map(\.1) == ["phone-1", nil])
        #expect(plan.remove == ["phone-2"])

        let file = FileManager.default.temporaryDirectory.appending(path: "phone-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let records = PhoneExportRecords(file: file)
        records.setSaves(true, "Anna@Example.org")
        records.setExport("phone-1", for: "c1", "anna@example.org")
        records.setGroup("group-1", "anna@example.org")
        let read = PhoneExportRecords(file: file)
        #expect(read.saves("anna@example.org") && read.exports("anna@example.org") == ["c1": "phone-1"])
        #expect(read.group("anna@example.org") == "group-1")
        let shapes: [Data] = [
            Data(), Data("{".utf8), Data("[]".utf8), Data("null".utf8), Data([0xFF, 0x00, 0x7B]),
            Data(#"{"saving":"anna","exports":[1],"groups":{"a":2},"handed":{"a":"b"}}"#.utf8),
            Data(#"{"saving":[1,2],"exports":{"a":{"c":3}}}"#.utf8)
        ]
        for bytes in shapes {
            let odd = FileManager.default.temporaryDirectory.appending(path: "phone-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: odd) }
            try bytes.write(to: odd)
            let oddRecords = PhoneExportRecords(file: odd)
            #expect(!oddRecords.saves("anna@example.org") && oddRecords.exports("anna@example.org").isEmpty)
            oddRecords.setSaves(true, "anna@example.org")
            #expect(PhoneExportRecords(file: odd).saves("anna@example.org"))
        }
        #if canImport(Contacts)
        func filled(_ details: ContactFields) -> CNMutableContact {
            let contact = CNMutableContact()
            SystemPhoneContacts.fill(contact, details, photo: nil)
            return contact
        }
        let person = filled(ContactFields(givenName: "Bo", familyName: "Ek", organization: "Ek AB", title: "Chef"))
        #expect(person.contactType == .person)
        #expect([person.givenName, person.familyName, person.organizationName, person.jobTitle] == ["Bo", "Ek", "Ek AB", "Chef"])
        #expect(filled(ContactFields(organization: "Ek AB")).contactType == .organization)
        #expect(filled(ContactFields(displayName: "Bo på hörnet")).givenName == "Bo på hörnet")
        let full = filled(ContactFields(
            givenName: "Bo", emails: [ContactEntry(label: "work", value: "bo@example.org")],
            phones: [ContactEntry(label: "cell", value: "+46 70 000 00 00"), ContactEntry(value: "08-000 00 00")],
            addresses: [ContactPlace(label: "home", street: "Gatan 1", locality: "Kungälv", postalCode: "442 30")]))
        #expect(full.emailAddresses.first?.label == CNLabelWork && full.phoneNumbers.map(\.label) == [CNLabelPhoneNumberMobile, nil])
        #expect(full.postalAddresses.first?.value.city == "Kungälv" && full.postalAddresses.first?.label == CNLabelHome)
        #expect(SystemPhoneContacts.label("", phone: false) == nil && SystemPhoneContacts.label("HOME", phone: false) == CNLabelHome)
        #expect(SystemPhoneContacts.label("other", phone: true) == CNLabelOther)
        #expect(SystemPhoneContacts.label("main", phone: true) == CNLabelPhoneNumberMain)
        #expect(SystemPhoneContacts.label("fax", phone: true) == CNLabelPhoneNumberOtherFax)
        #expect(SystemPhoneContacts.label("cell", phone: false) == "cell" && SystemPhoneContacts.label("boat", phone: true) == "boat")
        let details = ContactFields(
            givenName: "Bo", familyName: "Ek", emails: [ContactEntry(label: "work", value: "bo@example.org")],
            phones: [ContactEntry(label: "cell", value: "070")], addresses: [ContactPlace(label: "home", street: "Gatan 1")])
        #expect(SystemPhoneContacts.same(filled(details), filled(details)))
        let edits: [(inout ContactFields) -> Void] = [
            { $0.familyName = "Ekh" }, { $0.title = "Chef" }, { $0.phones = [ContactEntry(label: "cell", value: "071")] },
            { $0.addresses = [ContactPlace(label: "home", street: "Gatan 2")] }, { $0 = ContactFields(organization: "Ek AB") }
        ]
        for edit in edits {
            var changed = details
            edit(&changed)
            #expect(!SystemPhoneContacts.same(filled(details), filled(changed)))
        }
        #endif
    }
}
