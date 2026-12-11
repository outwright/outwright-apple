// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
import OutwrightClient

/// A request to open the contact editor: for a new contact (perhaps from an address) or an existing
/// one, by the engine's id.
struct ContactEditorRequest: Identifiable, Equatable {
    let id = UUID()
    var editing: String?
    var prefill: MailAddress?
    /// Opened from a card sheet, which opens again once the editor has gone.
    var returnsToCard = false
}

enum ContactEditError: Error, Equatable {
    /// No address book to put the contact in.
    case noBook
    /// Nothing has been filled in.
    case empty
    /// The engine did not keep it.
    case notSaved
}

/// The editor of one contact: a new one (in the chosen address book) or an existing one, read from
/// and saved through the engine (`contacts.get`, `contacts.save`).
@Observable @MainActor
final class ContactEditorModel {
    var details: ContactFields
    /// The contact's picture, as `ContactPhotos.prepared` made it; nil for none.
    var photo: Data?
    var book: String?
    /// Where a new contact can go: the books that can be written to, by account.
    private(set) var writableBooks: [(account: EngineAccount, books: [AddressBookRow])] = []
    let editing: String?
    /// The engine could not give the contact to edit (or the books): nothing is saved over it.
    private(set) var loadFailed = false
    /// The picture last picked could not be read or made small; the one before stays.
    private(set) var photoFailed = false
    /// The contact's own book and its account, when it is in one that can't take new contacts.
    private(set) var ownBook: (account: EngineAccount, book: AddressBookRow)?

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private var original: ContactFields?
    /// The details as the editor opened, to tell what the owner changed.
    @ObservationIgnored private var opened: ContactFields
    @ObservationIgnored private var openedPhoto: Data?
    @ObservationIgnored private var version: String?
    /// A new contact's save the engine did not answer: it may have made the contact, so it is never
    /// saved as new again.
    @ObservationIgnored private(set) var madeUnconfirmed = false

    init(app: AppModel, editing: String?, prefill: MailAddress?) {
        self.app = app
        self.editing = editing
        opened = Self.details(from: prefill)
        details = opened
    }

    /// Reads the contact being edited, its photo and the books from the engine.
    func load() async {
        let editing = editing
        let read = await app.onEngine { client throws(ClientError) in
            let books = try await client.addressBooks()
            guard let editing, let contact = try await client.contact(editing) else {
                return (books, ContactRow?.none, Data?.none)
            }
            let photo = contact.hasPhoto ? try await client.contactPhoto(editing) : nil
            return (books, Optional(contact), photo)
        }
        guard let read else {
            loadFailed = true
            return
        }
        let (books, stored, storedPhoto) = read
        let writable = app.engineAccounts.filter { !app.setup.isUnavailable($0) }
        writableBooks = writable.compactMap { account in
            let open = books.filter { $0.account == account.id && !$0.readOnly }
            return open.isEmpty ? nil : (account: account, books: open)
        }
        if let stored {
            original = stored.details
            opened = stored.details
            details = stored.details
            openedPhoto = storedPhoto
            photo = storedPhoto
            version = stored.version
            book = stored.book
            if let own = books.first(where: { $0.id == stored.book }),
                let account = app.engineAccounts.first(where: { $0.id == own.account }) {
                ownBook = (account, own)
            }
        }
        if book == nil {
            let inView = app.engineAccountInView.flatMap { account in
                writableBooks.first { $0.account.id == account.id }
            }
            book = (inView ?? writableBooks.first)?.books.first?.id
        }
    }

    /// The book and its account, for showing which one the contact goes to.
    var chosen: (account: EngineAccount, book: AddressBookRow)? {
        for group in writableBooks {
            if let found = group.books.first(where: { $0.id == book }) { return (group.account, found) }
        }
        return ownBook.flatMap { $0.book.id == book ? $0 : nil }
    }

    /// A new contact has nowhere to go: no account has an address book that can be written to.
    var hasNoBook: Bool { editing == nil && !loadFailed && writableBooks.isEmpty }

    /// What the chosen account's server can hold: Graph has three addresses, one mobile number,
    /// no `other` phone and one address of each kind, and takes no removal of a photo.
    var limits: ContactLimits {
        chosen?.book.isGraph == true ? .graph : .none
    }

    var canAddEmail: Bool {
        limits.maxEmails.map { details.emails.count < $0 } ?? true
    }

    var canAddAddress: Bool {
        !limits.onePerAddressLabel || !addressLabels(for: details.addresses.count).isEmpty
    }

    /// The labels the phone row at `index` may take (a row past the end: a new one).
    func phoneLabels(for index: Int) -> [String] {
        guard let maxMobile = limits.maxMobile else { return limits.phoneLabels }
        let others = details.phones.enumerated().filter { $0.offset != index && $0.element.label == "mobile" }
        return others.count < maxMobile ? limits.phoneLabels : limits.phoneLabels.filter { $0 != "mobile" }
    }

    var emailLabels: [String] { limits.emailLabels }

    /// The labels the address at `index` may take (a row past the end: a new one).
    func addressLabels(for index: Int) -> [String] {
        guard limits.onePerAddressLabel else { return ContactLimits.addressLabels }
        let taken = Set(details.addresses.enumerated().filter { $0.offset != index }.map(\.element.label))
        return ContactLimits.addressLabels.filter { !taken.contains($0) }
    }

    var newPhoneLabel: String { phoneLabels(for: details.phones.count).first ?? "" }
    var newAddressLabel: String { addressLabels(for: details.addresses.count).first ?? "home" }

    /// Something has been typed, added or removed since the editor opened.
    var hasChanges: Bool { details != opened || photo != openedPhoto }

    var canSave: Bool { book != nil && !loadFailed && !cleaned().isBlank && !isOverLimits }

    /// Takes a picked picture (nil when it could not be loaded), made small away from the main
    /// actor; one that can't be read keeps the photo there was and says so.
    func usePhoto(_ data: Data?) async {
        let prepared = await Task.detached { data.flatMap { ContactPhotos.prepared($0) } }.value
        guard let prepared else {
            photoFailed = true
            return
        }
        photoFailed = false
        photo = prepared
    }

    /// What is typed holds more than the chosen book's server can (rows typed for another book):
    /// it is not saved until it fits, so nothing is dropped on the way.
    var isOverLimits: Bool {
        let typed = cleaned()
        let mobile: Set<String> = ["mobile", "cell"]
        if let maxEmails = limits.maxEmails, typed.emails.count > maxEmails { return true }
        if let maxMobile = limits.maxMobile, typed.phones.filter({ mobile.contains($0.label) }).count > maxMobile {
            return true
        }
        if limits.fixedPhoneLabels,
            typed.phones.contains(where: { !limits.phoneLabels.contains($0.label) && !mobile.contains($0.label) }) {
            return true
        }
        guard limits.onePerAddressLabel else { return false }
        let labels = typed.addresses.map(\.label)
        return Set(labels).count < labels.count || labels.contains { !ContactLimits.addressLabels.contains($0) }
    }

    /// Saves the contact on the engine, which queues it for the server; its id.
    func save() async throws(ContactEditError) -> String {
        guard let book else { throw .noBook }
        let result = cleaned()
        if result.isBlank { throw .empty }
        // #240 text: not confirmed
        guard editing != nil || !madeUnconfirmed else { throw .notSaved }
        let save = editing.map { changes(of: $0, result) }
            ?? ContactSave(book: book, fields: result, photo: limits.photoAndTitle ? photo : nil)
        // Left unconfirmed (not answered, or cut off after it went), a new contact may have been made.
        let (saved, unconfirmed) = await EngineClient.writing { [app] () throws(ClientError) in
            try await app.onEngineResult { client throws(ClientError) in try await client.saveContact(save) }.get()
        }
        if unconfirmed, editing == nil { madeUnconfirmed = true }
        guard case .success(let contact) = saved else { throw .notSaved }
        if editing == nil { app.usage.signal(.contactCreated) }
        app.contactsChanged([contact.id])
        return contact.id
    }

    /// Only what the owner changed goes: what the engine holds now keeps the rest (sync may have
    /// changed it meanwhile).
    private func changes(of id: String, _ result: ContactFields) -> ContactSave {
        let base = cleaned(opened)
        var save = ContactSave(id: id, version: version)
        func changed<T: Equatable>(_ path: KeyPath<ContactFields, T>) -> T? {
            result[keyPath: path] == base[keyPath: path] ? nil : result[keyPath: path]
        }
        save.givenName = changed(\.givenName)
        save.familyName = changed(\.familyName)
        save.displayName = changed(\.displayName)
        save.organization = changed(\.organization)
        save.title = changed(\.title)
        save.note = changed(\.note)
        save.emails = changed(\.emails)
        save.phones = changed(\.phones)
        save.addresses = changed(\.addresses)
        if photo != openedPhoto {
            save.photo = photo.map(ContactSave.Photo.set) ?? .remove
        }
        return save
    }

    /// Deletes the contact on the engine; it is hidden at once.
    func delete() async throws(ContactEditError) {
        guard let editing else { return }
        let deleted = await app.onEngineResult { client throws(ClientError) in try await client.deleteContact(editing) }
        guard case .success = deleted else { throw .notSaved }
        app.contactsChanged([editing])
    }

    /// An address that doesn't look like one (no `@` with something either side and a dot after
    /// it): the editor says so, and saves it all the same.
    static func looksWrong(email: String) -> Bool {
        let text = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, let local = parts.first, let domain = parts.last else { return true }
        return local.isEmpty || text.contains(where: \.isWhitespace) || !domain.contains(".")
            || domain.hasPrefix(".") || domain.hasSuffix(".")
    }

    /// What is typed, trimmed, with the empty rows left out.
    private func cleaned(_ details: ContactFields? = nil) -> ContactFields {
        let details = details ?? self.details
        let trim = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var result = details
        result.givenName = trim(details.givenName)
        result.familyName = trim(details.familyName)
        result.organization = trim(details.organization)
        result.title = limits.photoAndTitle ? trim(details.title) : details.title
        result.note = trim(details.note)
        result.displayName = trim(details.displayName)
        let rows = { (items: [ContactEntry]) in
            items.map { ContactEntry(label: trim($0.label), value: trim($0.value), origin: $0.origin) }
                .filter { !$0.value.isEmpty }
        }
        result.emails = rows(details.emails)
        result.phones = rows(details.phones)
        result.addresses = details.addresses.map {
            ContactPlace(
                label: trim($0.label), street: trim($0.street), locality: trim($0.locality),
                region: trim($0.region), postalCode: trim($0.postalCode), country: trim($0.country),
                origin: $0.origin)
        }.filter { !$0.isBlank }
        // A new name would not show behind an old display name.
        if let original, original.givenName != result.givenName || original.familyName != result.familyName,
            original.displayName == result.displayName {
            result.displayName = ""
        }
        return result
    }

    private static func details(from address: MailAddress?) -> ContactFields {
        guard let address else { return ContactFields() }
        var result = ContactFields(emails: [ContactEntry(label: "", value: address.email)])
        let name = (address.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty && name.lowercased() != address.email.lowercased() {
            if let space = name.lastIndex(of: " ") {
                result.givenName = String(name[..<space]).trimmingCharacters(in: .whitespaces)
                result.familyName = String(name[name.index(after: space)...])
            } else {
                result.givenName = name
            }
        }
        return result
    }
}

extension ContactFields {
    /// Nothing worth keeping is filled in.
    fileprivate var isBlank: Bool {
        givenName.isEmpty && familyName.isEmpty && displayName.isEmpty && organization.isEmpty && title.isEmpty
            && note.isEmpty
            && emails.isEmpty && phones.isEmpty && addresses.isEmpty
    }
}

/// What an account's contacts can hold, for the editor to offer no more.
struct ContactLimits: Equatable {
    static let addressLabels = ["home", "work", "other"]

    var maxEmails: Int?
    var phoneLabels: [String]
    var emailLabels: [String]
    var maxMobile: Int?
    /// A phone holds only a label from `phoneLabels` (Graph); a vCard takes any label, or none.
    var fixedPhoneLabels: Bool
    var onePerAddressLabel: Bool
    /// A job title and a photo can be kept (vCard TITLE and PHOTO; Graph's jobTitle and photo).
    var photoAndTitle: Bool
    /// A photo can be taken away again.
    var removesPhoto: Bool

    static let none = ContactLimits(
        maxEmails: nil, phoneLabels: ["mobile", "work", "home", "other"], emailLabels: ["work", "home", "other"],
        maxMobile: nil, fixedPhoneLabels: false, onePerAddressLabel: false, photoAndTitle: true, removesPhoto: true)
    /// Graph.
    static let graph = ContactLimits(
        maxEmails: 3, phoneLabels: ["mobile", "work", "home"], emailLabels: ["other"], maxMobile: 1,
        fixedPhoneLabels: true, onePerAddressLabel: true, photoAndTitle: true, removesPhoto: false)
}

extension ContactEditorModel: UnsavedWork {
    /// Saved through `save`, as the editor's Save is.
    func saveForQuit() async -> Bool {
        do throws(ContactEditError) {
            _ = try await save()
            return true
        } catch {
            return false
        }
    }
}
