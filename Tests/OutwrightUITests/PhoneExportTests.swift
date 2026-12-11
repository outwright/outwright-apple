// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import OutwrightHandover
import Synchronization
import Testing

@testable import OutwrightUI

/// The iPhone's Contacts app, in memory: contacts and groups, Outwright's and the owner's own.
final class FakePhone: PhoneContacts {
    struct Entry: Equatable {
        var name: String
        var email: String = ""
    }

    struct State {
        var entries: [String: Entry] = [:]
        var groups: [String: (name: String, members: Set<String>)] = [:]
        var next = 1
        var denied = false
        /// Access given at the question, refused when saving (taken back in Settings meanwhile).
        var grants = true
        /// Contacts refuses to save a contact of these names.
        var refusing: Set<String> = []
    }

    private let state = Mutex(State())

    /// Contacts and groups the owner made in the Contacts app.
    init(
        ownContacts: [String: Entry] = [:], ownGroups: [String: (name: String, members: Set<String>)] = [:],
        grants: Bool = true, denied: Bool = false
    ) {
        state.withLock {
            $0.entries = ownContacts
            $0.groups = ownGroups
            $0.grants = grants
            $0.denied = denied
        }
    }

    var entries: [String: Entry] { state.withLock { $0.entries } }
    var groupNames: [String] { state.withLock { $0.groups.values.map(\.name).sorted() } }

    func members(named name: String) -> Set<String> {
        state.withLock { $0.groups.values.first { $0.name == name }?.members ?? [] }
    }

    /// What the owner does in the Contacts app.
    func change(_ body: (inout State) -> Void) {
        state.withLock { body(&$0) }
    }

    func requestAccess() async -> Bool { state.withLock { $0.grants } }

    func group(identifier: String?, name: String) throws(PhoneContactsError) -> (identifier: String, adopted: Bool) {
        try state.withLock { (state: inout State) throws(PhoneContactsError) -> (identifier: String, adopted: Bool) in
            guard !state.denied else { throw .denied }
            if let identifier, state.groups[identifier] != nil { return (identifier, false) }
            if let found = state.groups.first(where: { $0.value.name == name })?.key { return (found, true) }
            let made = "group-\(state.next)"
            state.next += 1
            state.groups[made] = (name, [])
            return (made, false)
        }
    }

    func members(ofGroup group: String) throws(PhoneContactsError) -> [PhoneMember] {
        try state.withLock { (state: inout State) throws(PhoneContactsError) -> [PhoneMember] in
            guard !state.denied else { throw .denied }
            return (state.groups[group]?.members ?? []).sorted().compactMap { id in
                state.entries[id].map { PhoneMember(identifier: id, name: $0.name, email: $0.email) }
            }
        }
    }

    func upsert(_ contact: PhoneContact, identifier: String?, group: String, addToGroup: Bool) throws(PhoneContactsError)
        -> String {
        try state.withLock { (state: inout State) throws(PhoneContactsError) -> String in
            guard !state.denied else { throw .denied }
            guard !state.refusing.contains(PhoneExportPlan.phoneName(contact.details)) else { throw .failed }
            var key = identifier ?? ""
            var add = addToGroup
            if identifier == nil || state.entries[key] == nil {
                key = "phone-\(state.next)"
                state.next += 1
                add = true
            }
            state.entries[key] = Entry(
                name: PhoneExportPlan.phoneName(contact.details),
                email: contact.details.emails.first?.value.lowercased() ?? "")
            if add { state.groups[group]?.members.insert(key) }
            return key
        }
    }

    func remove(identifiers: [String], group: String?) throws(PhoneContactsError) {
        try state.withLock { (state: inout State) throws(PhoneContactsError) in
            guard !state.denied else { throw .denied }
            for identifier in identifiers {
                state.entries[identifier] = nil
                for key in state.groups.keys { state.groups[key]?.members.remove(identifier) }
            }
            if let group, state.groups[group]?.members.isEmpty == true { state.groups[group] = nil }
        }
    }
}

private func contact(_ id: String, _ name: String) -> PhoneContact {
    PhoneContact(id: id, details: ContactFields(givenName: name))
}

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
    func add(_ name: String) async -> String {
        await contacts.add(name, in: book)
    }

    func export() async throws(PhoneContactsError) {
        try await app.exportToPhone(address)
    }

    func turn(_ isOn: Bool) {
        records.setSaves(isOn, address)
    }
}

@MainActor @Suite struct PhoneExportTests {
    @Test func planAddsChangesAndRemoves() {
        let kept = contact("c1", "Ann")
        let added = contact("c3", "Cia")
        let plan = PhoneExportPlan.plan(exported: ["c1": "phone-1", "c2": "phone-2"], wanted: [kept, added])
        #expect(plan.upsert.map(\.0) == [kept, added])
        #expect(plan.upsert.map(\.1) == ["phone-1", nil])
        #expect(plan.remove == ["phone-2"])
    }

    /// The engine says an account's contacts changed: its copy on the phone follows, with nothing
    /// asked of the owner.
    @Test func testPhoneExportOnBroadcast() async throws {
        let world = try await PhoneWorld.make()
        try await waitUntil { world.records.group(world.address) != nil }
        #expect(world.phone.entries.isEmpty, "no contacts yet")
        let ann = await world.add("Ann")
        await world.contacts.world.broadcastContacts(world.contacts.anna, added: [ann])
        try await waitUntil { !world.phone.entries.isEmpty }
        #expect(world.phone.entries.values.map(\.name) == ["Ann"])
        #expect(world.records.exports(world.address)[ann] != nil)
        await world.contacts.mail.changeContacts { $0.change(ann) { $0.fields.familyName = "Ek" } }
        await world.contacts.world.broadcastContacts(world.contacts.anna, changed: [ann])
        try await waitUntil { world.phone.entries.values.map(\.name) == ["Ann Ek"] }
        #expect(world.phone.entries.values.map(\.name) == ["Ann Ek"])
    }

    /// An upgrade hands over the phone contacts the Swift engine made. While the engine has none of
    /// the account's contacts yet they wait; then the one that is a contact's copy (same name and
    /// first address) is adopted and written over, never made twice, and the others, copies of
    /// nothing now, are removed. The owner's own contacts are never named.
    @Test func handedPhoneContactsAreAdoptedOrRemoved() async throws {
        let mine = FakePhone.Entry(name: "Owner's own")
        let phone = FakePhone(
            ownContacts: [
                "own-1": mine, "old-ann": FakePhone.Entry(name: "Ann Ek", email: "ann@example.org"),
                "old-gone": FakePhone.Entry(name: "Gone", email: "gone@example.org")
            ],
            ownGroups: ["old-group": ("anna@example.org", ["old-ann", "old-gone"])])
        let world = try await PhoneWorld.make(phone: phone, saving: false)
        world.records.takeHandover([
            OldPhoneContacts(address: "Anna@example.org", saves: true, group: "old-group", identifiers: ["old-ann", "old-gone"])
        ])
        #expect(world.app.savesContactsToPhone(world.address))
        try await world.export()
        #expect(world.phone.entries.count == 3, "the engine has no contacts yet")
        let ann = await world.add("Ann")
        await world.contacts.mail.changeContacts { contacts in
            contacts.change(ann) {
                $0.fields = ContactFields(givenName: "Ann", familyName: "Ek", emails: [ContactEntry(value: "ann@example.org")])
            }
        }
        try await world.export()
        #expect(world.phone.entries == ["own-1": mine, "old-ann": FakePhone.Entry(name: "Ann Ek", email: "ann@example.org")])
        #expect(world.records.exports(world.address) == [ann: "old-ann"])
        #expect(world.records.group(world.address) == "old-group")
    }

    /// The handed phone contacts are adopted only once the account's contacts sync has ended:
    /// while it has not (the engine has some of the contacts, the rest still coming), none is
    /// adopted or removed, so a copy of a contact not here yet is never taken for a copy of nothing.
    @Test func handedPhoneContactsWaitForTheContactsSync() async throws {
        let phone = FakePhone(
            ownContacts: [
                "old-ann": FakePhone.Entry(name: "Ann Ek", email: "ann@example.org"),
                "old-bo": FakePhone.Entry(name: "Bo Ek", email: "bo@example.org")
            ],
            ownGroups: ["old-group": ("anna@example.org", ["old-ann", "old-bo"])])
        let world = try await PhoneWorld.make(phone: phone, saving: false)
        world.records.takeHandover([
            OldPhoneContacts(address: "anna@example.org", saves: true, group: "old-group", identifiers: ["old-ann", "old-bo"])
        ])
        let ann = await world.add("Ann")
        await world.contacts.mail.changeContacts { contacts in
            contacts.change(ann) {
                $0.fields = ContactFields(givenName: "Ann", familyName: "Ek", emails: [ContactEntry(value: "ann@example.org")])
            }
        }
        await world.contacts.mail.fail("sync.refresh", code: "offline")
        try? await world.export()
        #expect(world.phone.entries["old-bo"] != nil, "Bo's copy waits: Bo's contact may not be here yet")
        #expect(world.records.handed(world.address) == ["old-ann", "old-bo"])

        await world.contacts.mail.succeed("sync.refresh")
        let bo = await world.add("Bo")
        await world.contacts.mail.changeContacts { contacts in
            contacts.change(bo) {
                $0.fields = ContactFields(givenName: "Bo", familyName: "Ek", emails: [ContactEntry(value: "bo@example.org")])
            }
        }
        try await world.export()
        #expect(world.records.exports(world.address) == [ann: "old-ann", bo: "old-bo"])
        #expect(world.records.handed(world.address).isEmpty)
        let refreshes = await world.contacts.world.commands("sync.refresh")
        #expect(refreshes.last?.params == ["area": "contacts", "account": world.stored])
    }

    /// A broadcast naming one contact of a large book reads that contact, not the whole book: the
    /// engine is asked for the one contact and its picture, whatever the book holds.
    @Test func testOneContactChangeExportsOneContact() async throws {
        let world = try await PhoneWorld.make()
        let photo = SyntheticImage.png(width: 4, height: 4)
        var ids: [String] = []
        for index in 0..<40 {
            ids.append(await world.contacts.add("Person\(index)", in: world.book, photo: photo))
        }
        try await world.export()
        #expect(world.phone.entries.count == 40)
        let gets = await world.contacts.world.commands("contacts.get").count
        let photos = await world.contacts.world.commands("contacts.photo").count

        let changed = ids[7]
        await world.contacts.mail.changeContacts { $0.change(changed) { $0.fields.familyName = "Ek" } }
        await world.contacts.world.broadcastContacts(world.contacts.anna, changed: [changed])
        try await waitUntil { world.phone.entries.values.contains { $0.name == "Person7 Ek" } }
        await world.app.phoneExport?.settle()
        #expect(world.phone.entries.values.contains { $0.name == "Person7 Ek" })
        let getsAfter = await world.contacts.world.commands("contacts.get").count - gets
        let photosAfter = await world.contacts.world.commands("contacts.photo").count - photos
        #expect(getsAfter <= 1)
        #expect(photosAfter <= 1)
        #expect(world.phone.entries.count == 40)

        // A contact named as removed goes from the phone, the others stay.
        let gone = ids[3]
        await world.contacts.mail.changeContacts { $0.remove(gone) }
        await world.contacts.world.broadcastContacts(world.contacts.anna, removed: [gone])
        try await waitUntil { world.phone.entries.count == 39 }
        #expect(world.phone.entries.count == 39)
        #expect(world.records.exports(world.address)[gone] == nil)
    }

    /// A change naming one contact after the owner deleted the account's group writes the whole
    /// account again: every contact is back in a group, not only the one named.
    @Test func aChangeAfterTheGroupWentWritesEveryContact() async throws {
        let world = try await PhoneWorld.make()
        let ann = await world.add("Ann")
        await world.add("Bo")
        try await world.export()
        world.phone.change { $0.groups = [:] }
        await world.contacts.mail.changeContacts { $0.change(ann) { $0.fields.familyName = "Ek" } }
        await world.contacts.world.broadcastContacts(world.contacts.anna, changed: [ann])
        try await waitUntil { world.phone.members(named: "anna@example.org").count == 2 }
        #expect(world.phone.members(named: "anna@example.org").count == 2)
        #expect(Set(world.phone.entries.values.map(\.name)) == ["Ann Ek", "Bo"])
    }

    /// A broadcast whose lists were cut short (`more`) has every contact read again, not only those
    /// it names.
    @Test func aBroadcastCutShortWritesEveryContact() async throws {
        let world = try await PhoneWorld.make()
        let ann = await world.add("Ann")
        let bo = await world.add("Bo")
        try await world.export()
        await world.contacts.mail.changeContacts { contacts in
            contacts.change(ann) { $0.fields.familyName = "Ek" }
            contacts.change(bo) { $0.fields.familyName = "Berg" }
        }
        await world.contacts.world.engine.broadcast("contacts", .object([
            "account": .string(world.contacts.anna), "added": .array([]), "changed": .array([.string(ann)]),
            "removed": .array([]), "more": .bool(true)
        ]))
        try await waitUntil { Set(world.phone.entries.values.map(\.name)) == ["Ann Ek", "Bo Berg"] }
        #expect(Set(world.phone.entries.values.map(\.name)) == ["Ann Ek", "Bo Berg"])
    }

    /// Many contacts broadcasts while an export runs make one more export, not one each.
    @Test func contactsBroadcastsAreCoalesced() async throws {
        let world = try await PhoneWorld.make()
        let ann = await world.add("Ann")
        try await world.export()
        #expect(!world.phone.entries.isEmpty)
        // The burst arrives while the first export's read is held, handed to the app in order: no
        // clock decides what overtakes what.
        let change = try JSONDecoder().decode(EngineEvent.self, from: Data(
            #"{"protocol":1,"type":"contacts","payload":{"account":"\#(world.contacts.anna)","added":[],"changed":["\#(ann)"],"removed":[]}}"#.utf8))
        let before = await world.contacts.world.commands("contacts.get").count
        await world.contacts.mail.hold("contacts.get")
        for _ in 0..<10 { world.app.engineBroadcast(change) }
        try await world.contacts.mail.whenHeld("contacts.get")
        await world.contacts.mail.release("contacts.get")
        await world.app.phoneExport?.settle()
        let lists = await world.contacts.world.commands("contacts.get").count - before
        #expect(lists >= 1)
        #expect(lists <= 2)
    }

    @Test func planRemovesDeletedContacts() async throws {
        let mine = FakePhone.Entry(name: "Owner's own")
        let world = try await PhoneWorld.make(phone: FakePhone(ownContacts: ["own-1": mine]))
        let ann = await world.add("Ann")
        let bo = await world.add("Bo")
        try await world.export()
        #expect(Set(world.phone.entries.values.map(\.name)) == ["Owner's own", "Ann", "Bo"])
        let annOnPhone = try #require(world.records.exports(world.address)[ann])
        #expect(world.phone.members(named: "anna@example.org").count == 2)

        await world.contacts.mail.changeContacts { contacts in
            contacts.remove(bo)
            contacts.change(ann) { $0.fields = ContactFields(givenName: "Ann", familyName: "Ek", emails: [ContactEntry(value: "ann@example.org")]) }
        }
        try await world.export()

        #expect(world.phone.entries == ["own-1": mine, annOnPhone: FakePhone.Entry(name: "Ann Ek", email: "ann@example.org")])
        #expect(world.records.exports(world.address) == [ann: annOnPhone])
    }

    @Test func turningOffRemovesExportedContactsOnly() async throws {
        let mine = FakePhone.Entry(name: "Owner's own")
        let world = try await PhoneWorld.make(phone: FakePhone(ownContacts: ["own-1": mine]), saving: false)
        await world.add("Ann")
        await world.add("Bo")
        try await world.app.settings.setSavesContactsToPhone(true, for: world.stored)
        #expect(Set(world.phone.entries.values.map(\.name)) == ["Owner's own", "Ann", "Bo"])
        #expect(world.app.savesContactsToPhone(world.address))

        try await world.app.settings.setSavesContactsToPhone(false, for: world.stored)
        #expect(world.phone.entries == ["own-1": mine])
        #expect(world.phone.groupNames.isEmpty)
        #expect(!world.app.savesContactsToPhone(world.address))
        #expect(world.records.exports(world.address).isEmpty)
    }

    @Test func refusedAccessLeavesExportOff() async throws {
        let world = try await PhoneWorld.make(phone: FakePhone(grants: false), saving: false)
        await world.add("Ann")
        await #expect(throws: AccountSettingsError.contactsDenied) {
            try await world.app.settings.setSavesContactsToPhone(true, for: world.stored)
        }
        #expect(!world.app.savesContactsToPhone(world.address))
        #expect(world.phone.entries.isEmpty)
    }

    @Test func refusalWhileSavingTurnsExportBackOff() async throws {
        let world = try await PhoneWorld.make(phone: FakePhone(denied: true), saving: false)
        await world.add("Ann")
        await #expect(throws: AccountSettingsError.contactsDenied) {
            try await world.app.settings.setSavesContactsToPhone(true, for: world.stored)
        }
        #expect(!world.app.savesContactsToPhone(world.address))
    }

    @Test func removingAccountRemovesItsExport() async throws {
        let mine = FakePhone.Entry(name: "Owner's own")
        let world = try await PhoneWorld.make(phone: FakePhone(ownContacts: ["own-1": mine]), saving: false)
        await world.add("Ann")
        try await world.app.settings.setSavesContactsToPhone(true, for: world.stored)
        #expect(world.phone.entries.count == 2)
        try await world.app.settings.removeAccount(world.stored)
        #expect(world.phone.entries == ["own-1": mine])
        #expect(world.records.addresses().isEmpty)
    }

    @Test func anAccountTheEngineNoLongerHasLosesItsExport() async throws {
        let mine = FakePhone.Entry(name: "Owner's own")
        let world = try await PhoneWorld.make(phone: FakePhone(ownContacts: ["own-1": mine]))
        await world.add("Ann")
        try await world.export()
        #expect(world.phone.entries.count == 2)
        let gone = world.contacts.anna
        await world.contacts.mail.changeContacts { $0.setBooks($0.books.filter { $0.account != gone }) }
        await world.contacts.mail.removeAccount(gone)
        await world.app.reloadEngineAccounts()
        await world.app.followPhoneExports()
        #expect(world.phone.entries == ["own-1": mine])
        #expect(world.phone.groupNames.isEmpty)
        #expect(world.records.addresses().isEmpty)
    }

    @Test func ownersGroupOfExportedContactsSurvivesTurningOff() async throws {
        let world = try await PhoneWorld.make(phone: FakePhone(ownGroups: ["family": ("Family", [])]))
        await world.add("Ann")
        try await world.export()
        let ann = try #require(world.phone.entries.first { $0.value.name == "Ann" }?.key)
        world.phone.change { $0.groups["family"]?.members.insert(ann) }

        world.turn(false)
        try await world.export()

        #expect(world.phone.entries.isEmpty)
        #expect(world.phone.groupNames == ["Family"])
        #expect(world.records.group(world.address) == nil)
    }

    @Test func exportedContactReturnsToTheGroup() async throws {
        let world = try await PhoneWorld.make()
        await world.add("Ann")
        try await world.export()
        let ann = try #require(world.phone.entries.first?.key)

        world.phone.change { state in
            for key in state.groups.keys { state.groups[key]?.members.remove(ann) }
        }
        try await world.export()
        #expect(world.phone.members(named: "anna@example.org") == [ann])

        world.phone.change { $0.groups = [:] }
        try await world.export()
        #expect(world.phone.members(named: "anna@example.org") == [ann])
        #expect(world.phone.entries.count == 1)
    }

    @Test func emptyGroupGoesWhenItsContactsAreAlreadyGone() async throws {
        let world = try await PhoneWorld.make()
        await world.add("Ann")
        try await world.export()
        world.phone.change { state in
            state.entries = [:]
            for key in state.groups.keys { state.groups[key]?.members = [] }
        }

        world.turn(false)
        try await world.export()

        #expect(world.phone.groupNames.isEmpty)
        #expect(world.records.addresses().isEmpty)
    }

    @Test func groupFoundByNameIsAdoptedWithOnlyMatchingMembers() async throws {
        let annOnPhone = FakePhone.Entry(name: "Ann", email: "ann@example.org")
        let zed = FakePhone.Entry(name: "Zed", email: "zed@example.org")
        let namesake = FakePhone.Entry(name: "Bo", email: "other@example.org")
        let world = try await PhoneWorld.make(phone: FakePhone(
            ownContacts: ["old-ann": annOnPhone, "zed": zed, "namesake": namesake],
            ownGroups: ["old": ("anna@example.org", ["old-ann", "zed", "namesake"])]), saving: false)
        let ann = await world.add("Ann")
        let bo = await world.add("Bo")

        world.turn(true)
        try await world.export()

        let exported = world.records.exports(world.address)
        #expect(exported[ann] == "old-ann")
        #expect(exported[bo].map { $0 != "namesake" } == true)
        #expect(world.phone.entries.count == 4)
        #expect(world.records.group(world.address) == "old")

        world.turn(false)
        try await world.export()
        #expect(world.phone.entries == ["zed": zed, "namesake": namesake])
        #expect(world.phone.members(named: "anna@example.org") == ["zed", "namesake"])
    }

    @Test func adoptionNeverClaimsAnotherAccountsCopy() async throws {
        let copy = FakePhone.Entry(name: "Ann", email: "ann@example.org")
        let world = try await PhoneWorld.make(phone: FakePhone(
            ownContacts: ["home-ann": copy], ownGroups: ["old": ("anna@example.org", ["home-ann"])]), saving: false)
        world.records.setExport("home-ann", for: "c999", "home@example.org")
        let ann = await world.add("Ann")

        world.turn(true)
        try await world.export()

        #expect(world.records.exports(world.address)[ann].map { $0 != "home-ann" } == true)
        #expect(world.phone.entries["home-ann"] == copy)
    }

    /// A contact Contacts refused in an export of the contacts a change named is tried again by the
    /// next export, though that one names another contact.
    @Test func testFailedContactRetriedByTheNextExport() async throws {
        let world = try await PhoneWorld.make()
        let ann = await world.add("Ann")
        let bo = await world.add("Bo")
        try await world.export()
        let export = try #require(world.app.phoneExport)
        let client = world.app.client
        world.phone.change { $0.refusing = ["Ann Ek"] }
        await world.contacts.mail.changeContacts { $0.change(ann) { $0.fields.familyName = "Ek" } }
        await export.follow(world.address, account: world.contacts.anna, engine: client, scope: .named([ann]))
        #expect(export.problems[world.address] == .failed)

        world.phone.change { $0.refusing = [] }
        await world.contacts.mail.changeContacts { $0.change(bo) { $0.fields.familyName = "Ek" } }
        await export.follow(world.address, account: world.contacts.anna, engine: client, scope: .named([bo]))
        #expect(Set(world.phone.entries.values.map(\.name)) == ["Ann Ek", "Bo Ek"])
        #expect(export.problems[world.address] == nil)
    }

    /// A refusal of access a change of the contacts runs into is told once, until the export next
    /// goes through or is asked for directly.
    @Test func refusedAccessIsReportedOncePerChange() async throws {
        let world = try await PhoneWorld.make()
        let ann = await world.add("Ann")
        try await world.export()
        world.phone.change { $0.denied = true }
        let export = try #require(world.app.phoneExport)
        let client = world.app.client

        await export.follow(world.address, account: world.contacts.anna, engine: client)
        #expect(export.problems[world.address] == .denied)
        await export.follow(world.address, account: world.contacts.anna, engine: client)
        #expect(export.problems[world.address] == nil, "told once")
        await #expect(throws: PhoneContactsError.denied) { try await world.export() }
        #expect(world.records.exports(world.address).count == 1)

        world.phone.change { $0.denied = false }
        world.turn(false)
        try await world.export()
        #expect(world.phone.entries.isEmpty)
        #expect(export.problems.isEmpty)
        _ = ann
    }

    @Test func accountNotSavingToPhoneExportsNothing() async throws {
        let world = try await PhoneWorld.make(saving: false)
        await world.add("Ann")
        try await world.export()
        #expect(world.phone.entries.isEmpty)
        #expect(world.phone.groupNames.isEmpty)
    }

    @Test func theRecordsAreKeptInTheirFile() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "phone-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let records = PhoneExportRecords(file: file)
        records.setSaves(true, "Anna@Example.org")
        records.setExport("phone-1", for: "c1", "anna@example.org")
        records.setGroup("group-1", "anna@example.org")
        let read = PhoneExportRecords(file: file)
        #expect(read.saves("anna@example.org"))
        #expect(read.exports("anna@example.org") == ["c1": "phone-1"])
        #expect(read.group("anna@example.org") == "group-1")
    }

    /// A records file that is no JSON, or JSON of the wrong shape, reads as no records and never
    /// traps; the records written after it read back.
    @Test func aRecordsFileOfTheWrongShapeReadsWithoutTrapping() throws {
        let files: [Data] = [
            Data(), Data("{".utf8), Data("[]".utf8), Data("null".utf8), Data([0xFF, 0x00, 0x7B]),
            Data(#"{"saving":"anna","exports":[1],"groups":{"a":2},"handed":{"a":"b"}}"#.utf8),
            Data(#"{"saving":[1,2],"exports":{"a":{"c":3}}}"#.utf8)
        ]
        for bytes in files {
            let file = FileManager.default.temporaryDirectory.appending(path: "phone-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            try bytes.write(to: file)
            let records = PhoneExportRecords(file: file)
            #expect(!records.saves("anna@example.org"))
            #expect(records.exports("anna@example.org").isEmpty)
            records.setSaves(true, "anna@example.org")
            #expect(PhoneExportRecords(file: file).saves("anna@example.org"))
        }
    }
}

@MainActor @Suite struct AccountUnsentContactsTests {
    /// The engine's contact changes waiting for the server are what removing the account would lose.
    @Test func removingAnAccountCountsItsUnsentContactChanges() async throws {
        let world = try await PhoneWorld.make()
        await world.contacts.mail.changeContacts { $0.pending[world.contacts.anna] = 2 }
        #expect(await world.app.settings.unsentWork(of: world.stored) == UnsentWork(changes: 2, messages: 0))
    }

    /// Turning contacts back on has the engine look for the account's addresses again.
    @Test func turningContactsOnLooksForTheirAddressAgain() async throws {
        let world = try await PhoneWorld.make()
        try await world.app.settings.setDAVOn(.contacts, true, for: world.stored)
        try await world.app.settings.setDAVOn(.calendars, true, for: world.stored)
        #expect(await world.contacts.mail.changeContacts { $0.lookups } == [world.contacts.anna, world.contacts.anna])
    }
}
