// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import Observation
public import OutwrightClient

/// A request to open a person card: from a contact (the engine's id), or from an address (and the
/// account of the message it came from).
public struct PersonRequest: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var address: MailAddress?
    public var contact: String?
    public var account: String?

    public init(id: UUID = UUID(), address: MailAddress? = nil, contact: String? = nil, account: String? = nil) {
        self.id = id
        self.address = address
        self.contact = contact
        self.account = account
    }
}

/// The card of one person, built around an address: the contact that has it, or the address alone;
/// with the mail, files and events with them, all as the engine has them.
@Observable @MainActor
final class PersonCardModel {
    private(set) var contact: ContactRow?
    /// The contact's picture.
    private(set) var photo: Data?
    private(set) var latest: [MailRow] = []
    /// More of the mail with this person than `latest`.
    private(set) var messages: [MailRow] = []
    /// The attachments of that mail whose bodies are held, newest first, at most 50.
    private(set) var files: [MailFile] = []
    /// The next `eventsShown` events the person organises or attends, then the last `eventsShown` gone.
    private(set) var events: [CalendarEventRow] = []
    private(set) var failed = false
    /// How many times the mail with this person has been looked up.
    private(set) var lookups = 0
    var conflict: ContactFields? { contact?.conflict }
    /// The contact is in an address book that can be written to.
    private(set) var canEdit = false
    var changeFailed: Bool { contact?.changeFailed ?? false }
    /// The failed change is a photo the server did not take.
    var photoFailed: Bool { contact?.photoFailed ?? false }

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let request: PersonRequest
    /// Waits out a settle (`settle`) between a change and its look.
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// The most files read for the card, the engine's bound unless a test sets less.
    @ObservationIgnored private let fileLimit: Int

    init(
        app: AppModel, request: PersonRequest,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        fileLimit: Int = 50
    ) {
        self.app = app
        self.request = request
        self.sleep = sleep
        self.fileLimit = fileLimit
    }

    var name: String {
        if let contact { return contact.name }
        let given = request.address?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return given.isEmpty ? (request.address?.email ?? "") : given
    }

    var organization: String { contact?.details.organization ?? "" }
    /// The job title.
    var title: String { contact?.details.title ?? "" }

    var emails: [ContactEntry] {
        if let contact { return contact.details.emails.filter { !$0.value.isEmpty } }
        return request.address.map { [ContactEntry(label: "", value: $0.email)] } ?? []
    }

    var phones: [ContactEntry] { contact?.details.phones.filter { !$0.value.isEmpty } ?? [] }

    /// An address that is no contact can become one.
    var canAddContact: Bool { contact == nil && request.address != nil }

    /// The address mail goes to: the one asked for, else the contact's first.
    var mailAddress: MailAddress? {
        let email = request.address?.email ?? emails.first?.value
        return email.map { MailAddress(name: name == $0 ? nil : name, email: $0) }
    }

    var callURL: URL? { phones.first.flatMap { Self.url("tel", $0.value) } }
    var messageURL: URL? { phones.first.flatMap { Self.url("sms", $0.value) } }

    /// Asks for a new message to the person: at once, or once the card sheet has gone (`AppModel.afterCard`).
    func mail() {
        guard let to = mailAddress else { return }
        app.afterCard { [app] in app.compose(.to(to)) }
    }

    /// Changes coming closer together than this are looked at once.
    static let settle = Duration.milliseconds(500)

    /// Reads the card, then again when the engine's contacts, mail or events change, until the task
    /// is cancelled: at most once per `settle` (a sync writing mail does so often), and only the part
    /// a change touches (a calendar change reads the events alone, a mail change the mail alone). A
    /// photo the server keeps apart (Graph) is asked for once the contact is known.
    func observe() async {
        let changes = app.cardChanges()
        await refresh()
        await loadPhoto(fetch: true)
        for await _ in changes.stream {
            do {
                try await sleep(Self.settle)
            } catch {
                return
            }
            let parts = changes.take()
            if parts.contains(.contact) {
                await refresh()
                await loadPhoto(fetch: false)
            } else {
                await refresh(parts)
            }
        }
    }

    /// A pull on the card: the contacts of the contact's account are synced again (every account's
    /// for an address no contact holds), as a pull on the list does.
    func pull() async {
        if let account = contact?.account {
            await app.onEngine { client throws(ClientError) in
                try await client.refresh(area: .contacts, account: account)
            }
            await app.updateAttention()
        } else {
            await app.pullContacts()
        }
        await refresh()
    }

    /// Sends the owner's own version again, over the server's newer one.
    func applyAgain() async throws(ClientError) {
        guard let id = contact?.id else { return }
        try await act(id) { client throws(ClientError) in try await client.resolveContact(id, keepMine: true) }
    }

    /// Keeps the server's version and drops the owner's, the photo too (read again from a server
    /// keeping photos apart).
    func discard() async throws(ClientError) {
        guard let id = contact?.id else { return }
        try await act(id) { client throws(ClientError) in try await client.resolveContact(id, keepMine: false) }
    }

    /// Gives up the change the server did not take: the server's version comes back, and with it
    /// the photo a server keeping photos apart (Graph) holds.
    func discardFailedChange() async throws(ClientError) {
        guard let id = contact?.id else { return }
        try await act(id) { client throws(ClientError) in try await client.discardFailedContactChange(id) }
    }

    /// Sends the photo the server did not take once more.
    func retryPhoto() async throws(ClientError) {
        guard let id = contact?.id else { return }
        try await act(id) { client throws(ClientError) in try await client.retryContactPhoto(id) }
    }

    /// The contact shows the change at once; its mail and events follow from the observation.
    private func act(
        _ id: String, _ change: @escaping @Sendable (EngineClient) async throws(ClientError) -> Void
    ) async throws(ClientError) {
        if case .failure(let error) = await app.onEngineResult(change) { throw error }
        app.contactsChanged([id])
        do throws(ClientError) {
            try await loadContact()
        } catch {
            failed = true
        }
        await loadPhoto(fetch: false)
    }

    /// Reads the card from the engine: the contact, then the mail, files and events with them.
    func refresh() async {
        do throws(ClientError) {
            try await loadContact()
        } catch {
            failed = true
            return
        }
        await refresh([.mail, .events])
    }

    /// Reads the mail and files with the person, the events, or both.
    private func refresh(_ parts: CardParts) async {
        let (addresses, now, limit) = (addresses, app.now(), fileLimit)
        let (mail, events) = (parts.contains(.mail), parts.contains(.events))
        guard mail || events else { return }
        guard let found = await app.onEngine({ client throws(ClientError) in
            (mail ? try await Self.mail(addresses, client) : nil,
                mail ? try await Self.files(addresses, client, limit: limit) : nil,
                events ? try await Self.events(addresses, now: now, client) : nil)
        }) else {
            failed = true
            return
        }
        if let messages = found.0 {
            lookups += 1
            self.messages = messages
            latest = Array(messages.prefix(3))
        }
        if let files = found.1 { self.files = files }
        if let events = found.2 { self.events = events }
        failed = false
    }

    private func loadContact() async throws(ClientError) {
        let request = request
        let read = await app.onEngineResult { client throws(ClientError) -> (ContactRow?, [AddressBookRow]) in
            let found: ContactRow?
            if let id = request.contact {
                found = try await client.contact(id)
            } else if let email = request.address?.email {
                let all = try await client.contacts(withEmail: email)
                if let held = all.first(where: { $0.account == request.account }) ?? all.first {
                    found = try await client.contact(held.id)
                } else {
                    found = nil
                }
            } else {
                found = nil
            }
            return (found, found == nil ? [] : try await client.addressBooks())
        }
        let (found, books) = try read.get()
        contact = found
        canEdit = found.flatMap { contact in books.first { $0.id == contact.book }.map { !$0.readOnly } } ?? false
        if found == nil { photo = nil }
    }

    private func loadPhoto(fetch: Bool) async {
        guard let contact else { return }
        photo = contact.hasPhoto || fetch ? await ContactPhotos.photo(contact.id, app: app, fetch: fetch) : nil
    }

    private var addresses: [String] {
        var seen = Set<String>()
        return emails.map { $0.value.lowercased() }.filter { seen.insert($0).inserted }
    }

    /// The search of a person's mail: from or to any of their addresses (the first ten).
    nonisolated private static func search(_ addresses: [String]) -> MailSearchAsk {
        MailSearchAsk(people: Array(addresses.prefix(10)))
    }

    /// The newest 50 messages from or to any of `addresses`.
    nonisolated private static func mail(_ addresses: [String], _ client: EngineClient) async throws(ClientError)
        -> [MailRow] {
        guard !addresses.isEmpty else { return [] }
        return try await client.search(search(addresses), limit: 50).rows
    }

    /// The attachments of that mail whose bodies are held, newest first, at most 50.
    nonisolated private static func files(_ addresses: [String], _ client: EngineClient, limit: Int)
        async throws(ClientError) -> [MailFile] {
        guard !addresses.isEmpty else { return [] }
        return try await client.files(search(addresses), limit: limit)
    }

    nonisolated static let eventsShown = 5

    /// The events within a year either way that one of `addresses` organises or attends (in any
    /// case): the coming ones from the soonest, then the past ones from the latest.
    nonisolated private static func events(_ addresses: [String], now: Date, _ client: EngineClient)
        async throws(ClientError) -> [CalendarEventRow] {
        guard !addresses.isEmpty else { return [] }
        let year: TimeInterval = 366 * 86_400
        let people = Array(addresses.prefix(50))
        // A window holds at most a year: one before now, one after.
        let before = try await client.events(from: now.addingTimeInterval(-year), to: now, people: people)
        let after = try await client.events(from: now, to: now.addingTimeInterval(year), people: people)
        var seen = Set<String>()
        let found = (before + after).filter { seen.insert($0.id + "#" + ($0.occurrence ?? "")).inserted }
        let coming = found.filter { $0.end > now }.sorted { $0.start < $1.start }
        let gone = found.filter { $0.end <= now }.sorted { $0.start > $1.start }
        return Array(coming.prefix(eventsShown)) + Array(gone.prefix(eventsShown))
    }

    /// `tel:` and `sms:` carry only dialling characters, so a stored value can't smuggle in more.
    static func url(_ scheme: String, _ number: String) -> URL? {
        let allowed = Set("0123456789+*#,;")
        let digits = String(number.filter { allowed.contains($0) }.prefix(64))
        guard digits.contains(where: \.isNumber) else { return nil }
        return URL(string: "\(scheme):\(digits)")
    }
}
