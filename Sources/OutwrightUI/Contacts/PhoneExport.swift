// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import OutwrightClient
public import OutwrightHandover

/// The contacts to save into an account's group (each over its phone contact, when it has one) and
/// the phone contacts to remove.
struct PhoneExportWrites: Sendable {
    let upsert: [(PhoneContact, String?)]
    let remove: [String]
}

/// What to do to bring the phone's copy of an account's contacts in step with them.
enum PhoneExportPlan {
    /// Every wanted contact is saved (over its phone contact, when it has one); a phone contact
    /// whose contact is no longer wanted is removed. Nothing else on the phone is named.
    static func plan(exported: [String: String], wanted: [PhoneContact]) -> PhoneExportWrites {
        let wantedIDs = Set(wanted.map(\.id))
        let upsert = wanted.map { ($0, exported[$0.id]) }
        let remove = exported.filter { !wantedIDs.contains($0.key) }.map(\.value).sorted()
        return PhoneExportWrites(upsert: upsert, remove: remove)
    }

    /// The name a contact shows on the phone, as `SystemPhoneContacts` writes it: given and family
    /// name, else the organisation, else the contact's name.
    static func phoneName(_ details: ContactFields) -> String {
        let trim = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let person = [trim(details.givenName), trim(details.familyName)].filter { !$0.isEmpty }
        if !person.isEmpty { return person.joined(separator: " ") }
        return trim(details.organization).isEmpty ? details.name : trim(details.organization)
    }

    /// Members of a group found by name (Outwright's group from before a reinstall) that are taken as
    /// the copies of not yet exported contacts: same phone name and same first e-mail address (never
    /// empty), and not already recorded for any account (`taken`). Every other member is the
    /// owner's, or another account's, and is never named.
    static func adopt(
        members: [PhoneMember], wanted: [PhoneContact], exported: [String: String], taken: Set<String>
    ) -> [String: String] {
        let taken = taken.union(exported.values)
        var free = members.filter { !taken.contains($0.identifier) && !$0.email.isEmpty }
        var found: [String: String] = [:]
        for contact in wanted where exported[contact.id] == nil {
            let name = phoneName(contact.details)
            let email = (contact.details.emails.first?.value ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            guard !email.isEmpty, let index = free.firstIndex(where: { $0.name == name && $0.email == email })
            else { continue }
            found[contact.id] = free[index].identifier
            free.remove(at: index)
        }
        return found
    }
}

/// Which of an account's contacts an export reads: every one, or only those a change named.
enum PhoneExportScope: Equatable, Sendable {
    case all
    case named(Set<String>)

    /// What an export waiting for the one running reads, when another change comes meanwhile.
    func merged(_ other: PhoneExportScope) -> PhoneExportScope {
        if case let .named(mine) = self, case let .named(theirs) = other { return .named(mine.union(theirs)) }
        return .all
    }
}

/// What the app keeps of the phone's copies, by account address: which accounts save their
/// contacts to the phone (the account's Save contacts to iPhone), the phone contact made for each
/// contact (by the engine's contact id) and the account's group. Kept in a file of the app's own
/// (nil: in memory, for tests); no contact's text is in it.
public final class PhoneExportRecords: @unchecked Sendable {
    struct State: Codable, Equatable {
        var saving: Set<String> = []
        var exports: [String: [String: String]] = [:]
        var groups: [String: String] = [:]
        /// The phone contacts the Swift engine made for each account, handed over by an upgrade:
        /// adopted as the copies of the engine's contacts, or removed, at the account's next export.
        /// Optional, so a file from before reads.
        var handed: [String: [String]]?
    }

    private let file: URL?
    private let lock = NSLock()
    private var state: State

    /// `file`: where the records are kept; nil keeps them in memory.
    public init(file: URL? = nil) {
        self.file = file
        let read = file.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(State.self, from: $0) }
        state = read ?? State()
    }

    private func change(_ body: (inout State) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        var next = state
        body(&next)
        guard next != state else { return }
        state = next
        guard let file, let data = try? JSONEncoder().encode(next) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func read<T>(_ body: (State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(state)
    }

    private static func key(_ address: String) -> String { address.lowercased() }

    /// Whether the account saves its contacts to the phone.
    public func saves(_ address: String) -> Bool { read { $0.saving.contains(Self.key(address)) } }

    func setSaves(_ isOn: Bool, _ address: String) {
        change { state in
            if isOn { state.saving.insert(Self.key(address)) } else { state.saving.remove(Self.key(address)) }
        }
    }

    /// The phone contact made for each of the account's contacts.
    public func exports(_ address: String) -> [String: String] { read { $0.exports[Self.key(address)] ?? [:] } }

    func setExport(_ identifier: String?, for contact: String, _ address: String) {
        change { $0.exports[Self.key(address), default: [:]][contact] = identifier }
    }

    /// The account's group on the phone.
    public func group(_ address: String) -> String? { read { $0.groups[Self.key(address)] } }

    func setGroup(_ identifier: String?, _ address: String) {
        change { $0.groups[Self.key(address)] = identifier }
    }

    /// What the Swift engine kept of each account's copy, from an upgrade's handover: whether it
    /// saves its contacts to the phone, its group (one recorded here stays), and its phone contacts
    /// to adopt or remove at the next export.
    public func takeHandover(_ handed: [OldPhoneContacts]) {
        change { state in
            for old in handed {
                let address = Self.key(old.address)
                if old.saves { state.saving.insert(address) }
                if state.groups[address] == nil, let group = old.group { state.groups[address] = group }
                let recorded = Set((state.exports[address] ?? [:]).values)
                let left = old.identifiers.filter { !recorded.contains($0) }
                if !left.isEmpty { state.handed = (state.handed ?? [:]).merging([address: left]) { $1 } }
            }
        }
    }

    /// The phone contacts the Swift engine made for the account and the export has not met yet.
    func handed(_ address: String) -> [String] { read { $0.handed?[Self.key(address)] ?? [] } }

    func clearHanded(_ address: String) {
        change { state in
            state.handed?[Self.key(address)] = nil
            if state.handed?.isEmpty == true { state.handed = nil }
        }
    }

    /// Every phone contact recorded, for any account.
    func allIdentifiers() -> Set<String> { read { Set($0.exports.values.flatMap(\.values)) } }

    /// The accounts with anything recorded.
    func addresses() -> Set<String> {
        read {
            $0.saving.union($0.exports.filter { !$0.value.isEmpty }.keys).union($0.groups.keys)
                .union(($0.handed ?? [:]).keys)
        }
    }

    /// The account's copies and group are gone from the phone.
    func clear(_ address: String) {
        change { state in
            state.exports[Self.key(address)] = nil
            state.groups[Self.key(address)] = nil
            state.handed?[Self.key(address)] = nil
        }
    }
}

/// The phone's copy of each account's contacts, one way: read from the engine and written to the
/// iPhone's Contacts, run whenever the engine says an account's contacts changed (a `contacts`
/// broadcast) and when the owner turns saving on or off. One export runs at a time; changes while
/// one runs make one more, not one each. The Contacts store is written away from the main actor.
@MainActor
public final class PhoneExport {
    let phone: any PhoneContacts
    let records: PhoneExportRecords
    private var running: Task<Void, Never>?
    /// The accounts (lower-cased) whose export, following a change, waits for the one running, and
    /// the contacts it reads: a change meanwhile is added to it.
    private var followQueued: [String: PhoneExportScope] = [:]
    /// The accounts whose refused access has been told since their export last went through.
    private var denialTold: Set<String> = []
    /// The accounts whose last export failed: their next export is whole, so a contact that failed
    /// is tried again whichever contacts the next change names.
    private var failedLast: Set<String> = []
    /// The accounts whose last export failed, and why: what their attention shows.
    public private(set) var problems: [String: PhoneContactsError] = [:]

    public init(phone: any PhoneContacts, records: PhoneExportRecords = PhoneExportRecords()) {
        self.phone = phone
        self.records = records
    }

    /// Asks the owner for access to the phone's Contacts; false when refused.
    func requestAccess() async -> Bool {
        await phone.requestAccess()
    }

    /// Brings the phone's copy of the account (by address; `account` its engine id, nil when the
    /// engine no longer has it) in step, after any export still running: saved, changed and removed
    /// for an account that saves to the phone; for one that doesn't, every phone contact recorded
    /// for it is removed, then its group once empty, and nothing else. A contact that fails is
    /// tried again next time; the first failure is thrown once the rest are done.
    /// `scope` is asked as the export starts: which contacts it reads.
    func sync(
        _ address: String, account: String?, engine: EngineClient,
        scope: @escaping @MainActor () -> PhoneExportScope = { .all }
    ) async throws(PhoneContactsError) {
        let previous = running
        let key = address.lowercased()
        let task = Task { () -> PhoneContactsError? in
            await previous?.value
            let asked = scope()
            let scope = self.failedLast.contains(key) ? .all : asked
            do throws(PhoneContactsError) {
                try await self.export(address, account: account, engine: engine, scope: scope)
                self.failedLast.remove(key)
                return nil
            } catch {
                self.failedLast.insert(key)
                return error
            }
        }
        running = Task { _ = await task.value }
        if let error = await task.value {
            problems[key] = error
            if error == .denied { denialTold.insert(key) }
            throw error
        }
        problems[key] = nil
        denialTold.remove(key)
    }

    /// The export a change of the contacts runs (`scope`: the contacts it named): a refused access
    /// shows as a problem once, until the export next goes through or is asked for directly.
    func follow(_ address: String, account: String?, engine: EngineClient, scope: PhoneExportScope = .all) async {
        let key = address.lowercased()
        // An export waiting for the one running reads the contacts as they are when it starts.
        if let queued = followQueued[key] {
            followQueued[key] = queued.merged(scope)
            return
        }
        followQueued[key] = scope
        let told = denialTold.contains(key)
        do throws(PhoneContactsError) {
            try await sync(address, account: account, engine: engine) { [weak self] in
                self?.followQueued.removeValue(forKey: key) ?? scope
            }
        } catch {
            if error == .denied, told { problems[address.lowercased()] = nil }
        }
    }

    /// Whether the account saves its contacts to the phone.
    public func saves(_ address: String) -> Bool { records.saves(address) }

    func setSaves(_ isOn: Bool, _ address: String) { records.setSaves(isOn, address) }

    /// Waits for the exports running or waiting (for tests).
    func settle() async {
        while let current = running {
            await current.value
            if running == current { return }
        }
    }

    /// The accounts with anything on the phone, or saving to it.
    func recordedAddresses() -> Set<String> { records.addresses() }

    private func export(
        _ address: String, account: String?, engine: EngineClient, scope: PhoneExportScope
    ) async throws(PhoneContactsError) {
        let exported = records.exports(address)
        let recordedGroup = records.group(address)
        guard let account, records.saves(address) else {
            let handed = records.handed(address)
            guard !exported.isEmpty || recordedGroup != nil || !handed.isEmpty else { return }
            let (phone, records) = (phone, records)
            try await Self.offMain { () throws(PhoneContactsError) in
                try phone.remove(identifiers: (exported.values.sorted() + handed), group: recordedGroup)
                records.clear(address)
            }
            return
        }
        // The Swift engine's copies are taken for the engine's contacts only once the account's
        // contacts have all come: until then a copy of one not here yet would look like a copy of
        // nothing, and its contact would be made twice. A sync that does not end now (offline)
        // leaves the phone as it is until the contacts next change.
        if !records.handed(address).isEmpty {
            do throws(ClientError) {
                _ = try await engine.refresh(area: .contacts, account: account)
            } catch {
                return
            }
        }
        let side = PhoneSide(address: address, phone: phone, records: records)
        // A change that named its contacts reads only those, once the account has its group on the
        // phone and no handed copies wait; a group gone meanwhile has the whole account written.
        if case let .named(ids) = scope, let group = recordedGroup, records.handed(address).isEmpty {
            let named = try await Self.named(ids, account: account, engine: engine)
            let done = try await Self.offMain { () throws(PhoneContactsError) -> Bool in
                try Self.savePart(named, exported: exported, group: group, on: side)
            }
            if done { return }
        }
        let wanted = try await Self.wanted(account, engine: engine)
        let (whole, wholeGroup) = (records.exports(address), records.group(address))
        try await Self.offMain { () throws(PhoneContactsError) in
            try Self.save(wanted, exported: whole, recordedGroup: wholeGroup, on: side)
        }
    }

    /// The account (by address), the phone's Contacts and the records of what is on it, as the
    /// work away from the main actor takes them.
    struct PhoneSide: Sendable {
        let address: String
        let phone: any PhoneContacts
        let records: PhoneExportRecords
    }

    /// Runs the Contacts store's work away from the main actor.
    private nonisolated static func offMain<T: Sendable>(
        _ body: @escaping @Sendable () throws(PhoneContactsError) -> T
    ) async throws(PhoneContactsError) -> T {
        let outcome = await Task.detached { () -> Result<T, PhoneContactsError> in
            do throws(PhoneContactsError) {
                return .success(try body())
            } catch {
                return .failure(error)
            }
        }.value
        return try outcome.get()
    }

    /// The contacts a change named, whole, with their photos (`wanted`), and those of them the
    /// account no longer has (`gone`).
    struct NamedContacts: Sendable {
        let wanted: [PhoneContact]
        let gone: Set<String>
    }

    /// Every contact of the account, whole, with its photo.
    private static func wanted(_ account: String, engine: EngineClient) async throws(PhoneContactsError)
        -> [PhoneContact] {
        do throws(ClientError) {
            let books = try await engine.addressBooks().filter { $0.account == account }.map(\.id)
            var wanted: [PhoneContact] = []
            for row in try await engine.contacts(books: books) {
                guard let whole = try await engine.contact(row.id) else { continue }
                let photo = whole.hasPhoto ? try await engine.contactPhoto(row.id) : nil
                wanted.append(PhoneContact(id: whole.id, details: whole.details, photo: photo))
            }
            return wanted
        } catch {
            // The engine's contacts could not be read: nothing on the phone changes.
            throw .failed
        }
    }

    /// The contacts a change named, read from the engine.
    private static func named(
        _ ids: Set<String>, account: String, engine: EngineClient
    ) async throws(PhoneContactsError) -> NamedContacts {
        do throws(ClientError) {
            var wanted: [PhoneContact] = []
            var gone: Set<String> = []
            for id in ids.sorted() {
                guard let whole = try await engine.contact(id), whole.account == account else {
                    gone.insert(id)
                    continue
                }
                let photo = whole.hasPhoto ? try await engine.contactPhoto(id) : nil
                wanted.append(PhoneContact(id: whole.id, details: whole.details, photo: photo))
            }
            return NamedContacts(wanted: wanted, gone: gone)
        } catch {
            throw .failed
        }
    }
}
