// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// The contacts as the engine has them: its `contacts` broadcasts handed to the screens and the
/// phone's copy, the owner's own edits told the same way, and the phone's copy turned on and off.
extension AppModel {
    /// A `contacts` broadcast: the screens read again, the named contacts' pictures too, and the
    /// account's copy on the phone follows.
    func contactsBroadcast(_ event: EngineEvent) {
        guard let change = event.payload?.decode(ContactsBroadcast.self) else { return }
        contactsChanged(change.named)
        // A broadcast that names every contact it changed has only those read again.
        let scope: PhoneExportScope = change.more || change.named.isEmpty ? .all : .named(change.named)
        followPhoneExport(account: change.account, scope: scope)
    }

    /// The owner changed these contacts here: the screens and the pictures read them again.
    func contactsChanged(_ ids: Set<String>) {
        contactChanges &+= 1
        for id in ids { contactStamps[id, default: 0] &+= 1 }
        for id in ids { contactPhotos[id] = nil }
        for listener in contactListeners.values { listener.yield() }
        cardsChanged(.contact)
    }

    /// How many times a contact has changed while the app runs: its picture is read again when
    /// this moves.
    func contactStamp(_ id: String) -> Int {
        contactStamps[id] ?? 0
    }

    /// What changed since a person card last read, as it comes, until the task reading it is
    /// cancelled: each card reads again only the part a change touches.
    func cardChanges() -> CardChanges {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let changes = CardChanges(stream: stream)
        let key = UUID()
        cardListeners[key] = CardListener(continuation: continuation, changes: changes)
        continuation.onTermination = { [weak self] _ in Task { @MainActor in self?.cardListeners[key] = nil } }
        return changes
    }

    /// Every change of the contacts from now on, the latest one kept while the list is busy, until
    /// the task reading it is cancelled.
    func contactUpdates() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let key = UUID()
        contactListeners[key] = continuation
        continuation.onTermination = { [weak self] _ in Task { @MainActor in self?.contactListeners[key] = nil } }
        return stream
    }

    /// Tells every person card that `parts` of what it may show changed.
    func cardsChanged(_ parts: CardParts) {
        for listener in cardListeners.values {
            listener.changes.waiting.formUnion(parts)
            listener.continuation.yield()
        }
    }

    /// A pull on the contacts: every account's contacts are synced again, its mail left alone.
    func pullContacts() async {
        await refreshOnEngine(.contacts)
        await updateAttention()
    }

    // MARK: - The phone's copy

    /// Whether the account (by address) saves its contacts to the iPhone's Contacts.
    public func savesContactsToPhone(_ address: String) -> Bool {
        phoneExport?.saves(address) ?? false
    }

    /// The engine's account at an address.
    private func engineAccount(address: String) -> EngineAccount? {
        engineAccounts.first { $0.address.caseInsensitiveCompare(address) == .orderedSame }
    }

    /// Brings the account's copy on the phone in step now; a failure is thrown.
    func exportToPhone(_ address: String) async throws(PhoneContactsError) {
        guard let phoneExport else { return }
        guard engineStatus == .ready else { throw .failed }
        try await phoneExport.sync(address, account: engineAccount(address: address)?.id, engine: client)
    }

    /// The account's contacts changed on the engine (`scope`: the contacts that did): its copy on
    /// the phone follows, a refusal told once.
    func followPhoneExport(account: String, scope: PhoneExportScope = .all) {
        guard let phoneExport, let address = engineAccounts.first(where: { $0.id == account })?.address,
            phoneExport.saves(address) || phoneExport.recordedAddresses().contains(address.lowercased())
        else { return }
        let client = client
        Task {
            await phoneExport.follow(address, account: account, engine: client, scope: scope)
            await updateAttention()
        }
    }

    /// Every account's copy on the phone brought in step, once the engine's accounts are known:
    /// those saving to the phone are saved, those that no longer save, or are gone, removed.
    func followPhoneExports() async {
        guard let phoneExport else { return }
        // Only accounts the engine said it no longer has lose their copy, never ones it could not say.
        guard let accounts = await onEngine({ client throws(ClientError) in try await client.accounts() }) else {
            return
        }
        let client = client
        for address in phoneExport.recordedAddresses().sorted() {
            let account = accounts.first { $0.address.caseInsensitiveCompare(address) == .orderedSame }
            if account == nil { phoneExport.setSaves(false, address) }
            // One turned off here keeps its choice, and its copy goes until it is on again.
            await phoneExport.follow(address, account: account?.off == true ? nil : account?.id, engine: client)
        }
    }

    /// The account turned off here (its copy on the phone goes, its choice kept) or on again (its
    /// copy comes back, where it saves).
    func followPhoneExport(account: String, off: Bool) async {
        guard let phoneExport, let address = heldAccounts.first(where: { $0.id == account })?.address,
            phoneExport.saves(address) || phoneExport.recordedAddresses().contains(address.lowercased())
        else { return }
        await phoneExport.follow(address, account: off ? nil : account, engine: client)
    }

    /// The accounts whose copy on the phone the last export could not make: the attention shows them.
    var phoneExportProblems: [String: PhoneContactsError] {
        phoneExport?.problems ?? [:]
    }
}

/// What of a person card a change touches.
struct CardParts: OptionSet, Sendable {
    let rawValue: Int
    /// The contact, and with it everything (its addresses may have changed).
    static let contact = CardParts(rawValue: 1)
    /// The mail and the files with the person.
    static let mail = CardParts(rawValue: 2)
    /// The events with the person.
    static let events = CardParts(rawValue: 4)
    static let all: CardParts = [.contact, .mail, .events]
}

/// A person card's changes: told as they come, and what they touched gathered until it reads.
@MainActor final class CardChanges {
    let stream: AsyncStream<Void>
    /// What changed since the card last took it.
    var waiting: CardParts = []

    init(stream: AsyncStream<Void>) {
        self.stream = stream
    }

    /// What changed since the last take.
    func take() -> CardParts {
        defer { waiting = [] }
        return waiting
    }
}

/// A person card that follows the changes.
struct CardListener {
    let continuation: AsyncStream<Void>.Continuation
    let changes: CardChanges
}
