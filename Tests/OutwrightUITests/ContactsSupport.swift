// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import ImageIO
import OutwrightClient
import OutwrightClientFakes
import OutwrightHandover
import Synchronization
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
