// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes

/// The engine's contacts for the screens' tests, held in memory and answered as
/// `protocol.md` has the contact commands: just enough of each for the screens to be
/// driven, and nothing the engine decides beyond what a test sets.
struct FakeContacts: Sendable {
    struct Contact: Sendable {
        var id: String
        var account: String
        var book: String
        var fields: ContactFields
        /// The version on the server, which Discard brings back.
        var server: ContactFields
        var photo: Data?
        var changeFailed = false
        var photoFailed = false
        var conflict: ContactFields?
        var revision = 1
    }

    /// The address books, as `contacts.books` gives them.
    var books: [AddressBookRow] = []
    private(set) var contacts: [Contact] = []
    /// Changes not yet on the server, by account.
    var pending: [String: Int] = [:]
    /// Commands that fail with this code, by name.
    var failing: [String: String] = [:]
    /// Every `contacts.save` taken, its params.
    private(set) var saves: [[String: String]] = []
    /// The accounts `accounts.dav_lookup` was asked about.
    private(set) var lookups: [String] = []
    /// The contacts whose photo a card asked a server for (`contacts.photo` with `fetch`).
    private(set) var fetchedPhotos: [String] = []
    private var numbers = 0

    // MARK: - Making the contacts

    @discardableResult
    mutating func addBook(_ name: String, account: String, readOnly: Bool = false, graph: Bool = false) -> String {
        numbers += 1
        let id = "b\(numbers)"
        books.append(AddressBookRow(id: id, account: account, name: name, readOnly: readOnly, via: graph ? "graph" : "cardDAV"))
        return id
    }

    @discardableResult
    mutating func add(_ fields: ContactFields, in book: String, photo: Data? = nil) -> String {
        numbers += 1
        let id = "c\(numbers)"
        let account = books.first { $0.id == book }?.account ?? ""
        contacts.append(Contact(id: id, account: account, book: book, fields: fields, server: fields, photo: photo))
        return id
    }

    func contact(_ id: String) -> Contact? {
        contacts.first { $0.id == id }
    }

    /// Changes a contact as a test needs (the server's sync, a refusal, a conflict).
    mutating func change(_ id: String, _ body: (inout Contact) -> Void) {
        guard let index = contacts.firstIndex(where: { $0.id == id }) else { return }
        body(&contacts[index])
    }

    mutating func remove(_ id: String) {
        contacts.removeAll { $0.id == id }
    }

    mutating func setBooks(_ list: [AddressBookRow]) {
        books = list
    }

    // MARK: - Answering

    /// The answer to a contact command; nil for a command of another kind.
    mutating func answer(_ request: CommandRequest) -> [JSONValue]? {
        let params = request.params
        guard request.command.hasPrefix("contacts.") || request.command == "accounts.dav_lookup" else { return nil }
        if let code = failing[request.command] { return [ScriptedEngine.error(code)] }
        switch request.command {
        case "contacts.books":
            return result(["books": .array(books.map(Self.json))])
        case "contacts.list":
            // A page: the first `limit`, as the engine's first page is.
            let limit = params["limit"].flatMap(Int.init) ?? Int.max
            return result(["contacts": .array(listed(params).prefix(limit).map { Self.json($0, full: false) })])
        case "contacts.search":
            let words = (params["query"] ?? "").lowercased().split(separator: " ")
            let found = sorted(contacts).filter { contact in
                let text = ([contact.fields.name, contact.fields.organization] + contact.fields.emails.map(\.value)
                    + contact.fields.phones.map(\.value)).joined(separator: " ").lowercased()
                return words.allSatisfy { text.contains($0) }
            }
            return result(["contacts": .array(found.map { Self.json($0, full: false) })])
        case "contacts.get":
            guard let found = contact(params["id"] ?? "") else { return [ScriptedEngine.error("not_found")] }
            return result(["contact": Self.json(found, full: true)])
        case "contacts.photo":
            guard let found = contact(params["id"] ?? "") else { return [ScriptedEngine.error("not_found")] }
            if params["fetch"] == "yes" { fetchedPhotos.append(found.id) }
            return result(["id": .string(found.id), "data": .string(found.photo?.base64EncodedString() ?? "")])
        case "contacts.save": return save(params)
        case "contacts.delete":
            guard let found = contact(params["id"] ?? "") else { return [ScriptedEngine.error("not_found")] }
            remove(found.id)
            pending[found.account, default: 0] += 1
            return result(["id": .string(found.id)])
        case "contacts.resolve":
            guard let found = contact(params["id"] ?? ""), let mine = found.conflict else {
                return [ScriptedEngine.error("no_conflict")]
            }
            change(found.id) { contact in
                if params["keep"] == "mine" { contact.fields = mine }
                contact.conflict = nil
            }
            return result(["contact": Self.json(contact(found.id) ?? found, full: true)])
        case "contacts.discard_failed":
            guard let found = contact(params["id"] ?? "") else { return [ScriptedEngine.error("not_found")] }
            change(found.id) { contact in
                contact.fields = contact.server
                contact.changeFailed = false
                contact.photoFailed = false
            }
            pending[found.account] = 0
            return result(["id": .string(found.id)])
        case "contacts.retry_photo":
            guard let found = contact(params["id"] ?? "") else { return [ScriptedEngine.error("not_found")] }
            change(found.id) { contact in
                contact.changeFailed = false
                contact.photoFailed = false
            }
            return result(["id": .string(found.id)])
        case "contacts.pending":
            return result(["count": .number(Double(pending[params["account"] ?? ""] ?? 0))])
        case "accounts.dav_lookup":
            lookups.append(params["account"] ?? "")
            return result(["account": .string(params["account"] ?? "")])
        default:
            return [ScriptedEngine.error("resolve_failed")]
        }
    }

    private func listed(_ params: [String: String]) -> [Contact] {
        let books = params["books"].map { Set($0.split(separator: ",").map(String.init)) }
        let query = (params["query"] ?? "").lowercased()
        let email = params["email"]?.lowercased()
        return sorted(contacts).filter { contact in
            guard books?.contains(contact.book) ?? true else { return false }
            if let email { return contact.fields.emails.contains { $0.value.lowercased() == email } }
            guard !query.isEmpty else { return true }
            let fields = [contact.fields.displayName, contact.fields.givenName, contact.fields.familyName,
                contact.fields.organization, contact.fields.givenName + " " + contact.fields.familyName]
                + contact.fields.emails.map(\.value)
            return fields.contains { $0.lowercased().contains(query) }
        }
    }

    /// In the engine's order: by family name, else name, Å Ä Ö after Z.
    private func sorted(_ list: [Contact]) -> [Contact] {
        func key(_ contact: Contact) -> String {
            let family = contact.fields.familyName.trimmingCharacters(in: .whitespaces)
            let base = (family.isEmpty ? contact.fields.name : family).lowercased()
                .replacingOccurrences(of: "å", with: "{").replacingOccurrences(of: "ä", with: "|")
                .replacingOccurrences(of: "ö", with: "}")
            return base.folding(options: .diacriticInsensitive, locale: nil)
        }
        return list.sorted { (key($0), $0.id) < (key($1), $1.id) }
    }

    private mutating func save(_ params: [String: String]) -> [JSONValue] {
        saves.append(params)
        var fields: ContactFields
        let index = params["id"].flatMap { id in contacts.firstIndex { $0.id == id } }
        if params["id"] != nil, index == nil { return [ScriptedEngine.error("not_found")] }
        if let index {
            fields = contacts[index].fields
        } else {
            guard let book = params["book"] ?? books.first(where: { !$0.readOnly })?.id,
                books.contains(where: { $0.id == book && !$0.readOnly })
            else { return [ScriptedEngine.error("no_contacts")] }
            fields = ContactFields()
            _ = book
        }
        let fresh = index.map { params["version"] == Self.version(contacts[$0]) } ?? true
        if let text = params["given_name"] { fields.givenName = text }
        if let text = params["family_name"] { fields.familyName = text }
        if let text = params["display_name"] { fields.displayName = text }
        if let text = params["organization"] { fields.organization = text }
        if let text = params["title"] { fields.title = text }
        if let text = params["note"] { fields.note = text }
        if let text = params["emails"] { fields.emails = Self.entries(text, origins: fresh) }
        if let text = params["phones"] { fields.phones = Self.entries(text, origins: fresh) }
        if let text = params["addresses"] { fields.addresses = Self.places(text, origins: fresh) }
        guard !fields.name.isEmpty else { return [ScriptedEngine.error("resolve_failed")] }
        let photo = params["photo"].flatMap { Data(base64Encoded: $0) }
        let id: String
        if let index {
            contacts[index].fields = fields
            contacts[index].revision += 1
            if let photo { contacts[index].photo = photo }
            if params["remove_photo"] == "yes" { contacts[index].photo = nil }
            id = contacts[index].id
            pending[contacts[index].account, default: 0] += 1
        } else {
            id = add(fields, in: params["book"] ?? books.first { !$0.readOnly }?.id ?? "", photo: photo)
            if let made = contact(id) { pending[made.account, default: 0] += 1 }
        }
        return result(["contact": contact(id).map { Self.json($0, full: true) } ?? .null])
    }

    private static func entries(_ text: String, origins: Bool) -> [ContactEntry] {
        let list = (try? JSONDecoder().decode([[String: String]].self, from: Data(text.utf8))) ?? []
        return list.compactMap { entry in
            guard let value = entry["value"], !value.isEmpty else { return nil }
            return ContactEntry(label: entry["label"] ?? "", value: value, origin: origins ? entry["origin"].flatMap { Int($0) } : nil)
        }
    }

    private static func places(_ text: String, origins: Bool) -> [ContactPlace] {
        let list = (try? JSONDecoder().decode([[String: String]].self, from: Data(text.utf8))) ?? []
        return list.map { entry in
            ContactPlace(
                label: entry["label"] ?? "", street: entry["street"] ?? "", locality: entry["locality"] ?? "",
                region: entry["region"] ?? "", postalCode: entry["postal_code"] ?? "", country: entry["country"] ?? "",
                origin: origins ? entry["origin"].flatMap { Int($0) } : nil)
        }.filter { !$0.isBlank }
    }

    static func version(_ contact: Contact) -> String { "v\(contact.revision)" }

    private func result(_ members: [String: JSONValue]) -> [JSONValue] {
        [ScriptedEngine.result(.object(members))]
    }

    static func json(_ book: AddressBookRow) -> JSONValue {
        .object([
            "id": .string(book.id), "account": .string(book.account), "name": .string(book.name),
            "read_only": .bool(book.readOnly), "via": .string(book.via)
        ])
    }

    static func json(_ contact: Contact, full: Bool) -> JSONValue {
        var members = fields(contact.fields, full: full)
        members["id"] = .string(contact.id)
        members["account"] = .string(contact.account)
        members["book"] = .string(contact.book)
        members["photo"] = .bool(contact.photo != nil)
        if full {
            members["change_failed"] = .bool(contact.changeFailed)
            members["photo_failed"] = .bool(contact.photoFailed)
            members["version"] = .string(version(contact))
            if let mine = contact.conflict { members["conflict"] = .object(fields(mine, full: true)) }
        }
        return .object(members)
    }

    private static func fields(_ fields: ContactFields, full: Bool) -> [String: JSONValue] {
        func entry(_ entry: ContactEntry) -> JSONValue {
            var members: [String: JSONValue] = ["label": .string(entry.label), "value": .string(entry.value)]
            if full, let origin = entry.origin { members["origin"] = .number(Double(origin)) }
            return .object(members)
        }
        var members: [String: JSONValue] = [
            "name": .string(fields.name), "given_name": .string(fields.givenName), "family_name": .string(fields.familyName),
            "display_name": .string(fields.displayName), "organization": .string(fields.organization),
            "emails": .array(fields.emails.map(entry)), "phones": .array(fields.phones.map(entry))
        ]
        if full {
            members["title"] = .string(fields.title)
            members["note"] = .string(fields.note)
            members["addresses"] = .array(fields.addresses.map { place in
                var row: [String: JSONValue] = [
                    "label": .string(place.label), "street": .string(place.street), "locality": .string(place.locality),
                    "region": .string(place.region), "postal_code": .string(place.postalCode), "country": .string(place.country)
                ]
                if let origin = place.origin { row["origin"] = .number(Double(origin)) }
                return .object(row)
            })
        }
        return members
    }
}
