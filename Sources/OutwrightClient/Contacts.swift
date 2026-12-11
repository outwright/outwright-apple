// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// An address or a number of a contact with its label (protocol.md, Contacts): both someone's text.
/// `origin` is where `contacts.get` read it from in the server's card, sent back with an edit.
public struct ContactEntry: Sendable, Hashable, Codable {
    public var label: String
    public var value: String
    public var origin: Int?

    public init(label: String = "", value: String, origin: Int? = nil) {
        self.label = label
        self.value = value
        self.origin = origin
    }

    enum CodingKeys: String, CodingKey { case label, value, origin }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        label = try row.decodeIfPresent(String.self, forKey: .label) ?? ""
        value = try row.decodeIfPresent(String.self, forKey: .value) ?? ""
        origin = try row.decodeIfPresent(Int.self, forKey: .origin)
    }

    /// As `contacts.save` takes it: every value text.
    var wire: [String: String] {
        var fields = ["label": label, "value": value]
        if let origin { fields["origin"] = String(origin) }
        return fields
    }
}

/// A postal address of a contact; every part someone's text.
public struct ContactPlace: Sendable, Hashable, Codable {
    public var label: String
    public var street: String
    public var locality: String
    public var region: String
    public var postalCode: String
    public var country: String
    public var origin: Int?

    public init(
        label: String = "", street: String = "", locality: String = "", region: String = "", postalCode: String = "",
        country: String = "", origin: Int? = nil
    ) {
        self.label = label
        self.street = street
        self.locality = locality
        self.region = region
        self.postalCode = postalCode
        self.country = country
        self.origin = origin
    }

    enum CodingKeys: String, CodingKey {
        case label, street, locality, region, country, origin
        case postalCode = "postal_code"
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        label = try row.decodeIfPresent(String.self, forKey: .label) ?? ""
        street = try row.decodeIfPresent(String.self, forKey: .street) ?? ""
        locality = try row.decodeIfPresent(String.self, forKey: .locality) ?? ""
        region = try row.decodeIfPresent(String.self, forKey: .region) ?? ""
        postalCode = try row.decodeIfPresent(String.self, forKey: .postalCode) ?? ""
        country = try row.decodeIfPresent(String.self, forKey: .country) ?? ""
        origin = try row.decodeIfPresent(Int.self, forKey: .origin)
    }

    /// Nothing of an address is filled in.
    public var isBlank: Bool {
        street.isEmpty && locality.isEmpty && region.isEmpty && postalCode.isEmpty && country.isEmpty
    }

    var wire: [String: String] {
        var fields = [
            "label": label, "street": street, "locality": locality, "region": region, "postal_code": postalCode,
            "country": country
        ]
        if let origin { fields["origin"] = String(origin) }
        return fields
    }
}

/// What a contact shows and the editor edits: names, organisation, title, note, addresses, numbers
/// and postal addresses.
public struct ContactFields: Sendable, Hashable, Decodable {
    public var givenName: String
    public var familyName: String
    public var displayName: String
    public var organization: String
    public var title: String
    public var note: String
    public var emails: [ContactEntry]
    public var phones: [ContactEntry]
    public var addresses: [ContactPlace]

    public init(
        givenName: String = "", familyName: String = "", displayName: String = "", organization: String = "",
        title: String = "", note: String = "", emails: [ContactEntry] = [], phones: [ContactEntry] = [],
        addresses: [ContactPlace] = []
    ) {
        self.givenName = givenName
        self.familyName = familyName
        self.displayName = displayName
        self.organization = organization
        self.title = title
        self.note = note
        self.emails = emails
        self.phones = phones
        self.addresses = addresses
    }

    enum CodingKeys: String, CodingKey {
        case organization, title, note, emails, phones, addresses
        case givenName = "given_name", familyName = "family_name", displayName = "display_name"
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        givenName = try row.decodeIfPresent(String.self, forKey: .givenName) ?? ""
        familyName = try row.decodeIfPresent(String.self, forKey: .familyName) ?? ""
        displayName = try row.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        organization = try row.decodeIfPresent(String.self, forKey: .organization) ?? ""
        title = try row.decodeIfPresent(String.self, forKey: .title) ?? ""
        note = try row.decodeIfPresent(String.self, forKey: .note) ?? ""
        emails = try row.decodeIfPresent([ContactEntry].self, forKey: .emails) ?? []
        phones = try row.decodeIfPresent([ContactEntry].self, forKey: .phones) ?? []
        addresses = try row.decodeIfPresent([ContactPlace].self, forKey: .addresses) ?? []
    }

    /// How the contact is shown, as the engine names it: the display name, else given and family
    /// name, else the organisation, else the first address.
    public var name: String {
        let trim = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if !trim(displayName).isEmpty { return trim(displayName) }
        let person = [givenName, familyName].filter { !trim($0).isEmpty }.joined(separator: " ")
        if !trim(person).isEmpty { return trim(person) }
        if !trim(organization).isEmpty { return trim(organization) }
        return emails.first.map { trim($0.value) } ?? ""
    }
}

/// A contact as the contact commands answer it (protocol.md, Contacts): opaque ids, its name as
/// shown, its fields, and from `contacts.get` what the card shows of a change the server did not
/// take.
public struct ContactRow: Sendable, Hashable, Identifiable, Decodable {
    public var id: String
    public var account: String
    public var book: String
    public var name: String
    public var details: ContactFields
    public var hasPhoto: Bool
    public var changeFailed: Bool
    public var photoFailed: Bool
    /// The owner's version, held beside the server's newer card.
    public var conflict: ContactFields?
    /// What the details were read as: `contacts.save` is given it back.
    public var version: String?

    public init(
        id: String, account: String, book: String, details: ContactFields, name: String? = nil, hasPhoto: Bool = false,
        changeFailed: Bool = false, photoFailed: Bool = false, conflict: ContactFields? = nil, version: String? = nil
    ) {
        self.id = id
        self.account = account
        self.book = book
        self.details = details
        self.name = name ?? details.name
        self.hasPhoto = hasPhoto
        self.changeFailed = changeFailed
        self.photoFailed = photoFailed
        self.conflict = conflict
        self.version = version
    }

    enum CodingKeys: String, CodingKey {
        case id, account, book, name, conflict, version
        case hasPhoto = "photo", changeFailed = "change_failed", photoFailed = "photo_failed"
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        id = try row.decode(String.self, forKey: .id)
        account = try row.decodeIfPresent(String.self, forKey: .account) ?? ""
        book = try row.decodeIfPresent(String.self, forKey: .book) ?? ""
        details = try ContactFields(from: decoder)
        name = try row.decodeIfPresent(String.self, forKey: .name) ?? details.name
        hasPhoto = try row.decodeIfPresent(Bool.self, forKey: .hasPhoto) ?? false
        changeFailed = try row.decodeIfPresent(Bool.self, forKey: .changeFailed) ?? false
        photoFailed = try row.decodeIfPresent(Bool.self, forKey: .photoFailed) ?? false
        conflict = try row.decodeIfPresent(ContactFields.self, forKey: .conflict)
        version = try row.decodeIfPresent(String.self, forKey: .version).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// An address book of `contacts.books`: its name the server's.
public struct AddressBookRow: Sendable, Hashable, Identifiable, Decodable {
    public var id: String
    public var account: String
    public var name: String
    public var readOnly: Bool
    /// How its account's contacts come: `cardDAV` or `graph`.
    public var via: String

    public init(id: String, account: String, name: String, readOnly: Bool = false, via: String = "cardDAV") {
        self.id = id
        self.account = account
        self.name = name
        self.readOnly = readOnly
        self.via = via
    }

    enum CodingKeys: String, CodingKey {
        case id, account, name, via
        case readOnly = "read_only"
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        id = try row.decode(String.self, forKey: .id)
        account = try row.decodeIfPresent(String.self, forKey: .account) ?? ""
        name = try row.decodeIfPresent(String.self, forKey: .name) ?? ""
        readOnly = try row.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        via = try row.decodeIfPresent(String.self, forKey: .via) ?? "cardDAV"
    }

    /// Its contacts come over Graph, which holds less than a vCard.
    public var isGraph: Bool { via == "graph" }
}

/// What the contact editor saves (`contacts.save`): a new contact in `book`, or an existing one's
/// fields given (nil: as held), each list given in place of the list.
public struct ContactSave: Sendable, Equatable {
    /// What becomes of the photo.
    public enum Photo: Sendable, Equatable {
        case keep
        case set(Data)
        case remove
    }

    public var id: String?
    public var book: String?
    /// The contact's version as the editor opened it.
    public var version: String?
    public var givenName: String?
    public var familyName: String?
    public var displayName: String?
    public var organization: String?
    public var title: String?
    public var note: String?
    public var emails: [ContactEntry]?
    public var phones: [ContactEntry]?
    public var addresses: [ContactPlace]?
    public var photo = Photo.keep

    public init(id: String? = nil, book: String? = nil, version: String? = nil) {
        self.id = id
        self.book = book
        self.version = version
    }

    /// A new contact with every field.
    public init(book: String, fields: ContactFields, photo: Data?) {
        self.book = book
        givenName = fields.givenName
        familyName = fields.familyName
        displayName = fields.displayName
        organization = fields.organization
        title = fields.title
        note = fields.note
        emails = fields.emails
        phones = fields.phones
        addresses = fields.addresses
        self.photo = photo.map(Photo.set) ?? .keep
    }

    var params: [String: String] {
        var params: [String: String] = [:]
        let texts: [(String, String?)] = [
            ("id", id), ("book", book), ("version", version), ("given_name", givenName), ("family_name", familyName),
            ("display_name", displayName), ("organization", organization), ("title", title), ("note", note)
        ]
        for (key, value) in texts { if let value { params[key] = value } }
        if let emails { params["emails"] = Self.list(emails.map(\.wire)) }
        if let phones { params["phones"] = Self.list(phones.map(\.wire)) }
        if let addresses { params["addresses"] = Self.list(addresses.map(\.wire)) }
        switch photo {
        case .keep: break
        case .set(let data): params["photo"] = data.base64EncodedString()
        case .remove: params["remove_photo"] = "yes"
        }
        return params
    }

    private static func list(_ objects: [[String: String]]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(objects)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}

/// What a `contacts` broadcast says of one account's contacts, by id.
public struct ContactsBroadcast: Sendable, Equatable, Decodable {
    public var account: String
    public var added: [String]
    public var changed: [String]
    public var removed: [String]
    /// The lists were cut short: more contacts changed than they name.
    public var more: Bool

    enum CodingKeys: String, CodingKey { case account, added, changed, removed, more }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        account = try row.decodeIfPresent(String.self, forKey: .account) ?? ""
        added = try row.decodeIfPresent([String].self, forKey: .added) ?? []
        changed = try row.decodeIfPresent([String].self, forKey: .changed) ?? []
        removed = try row.decodeIfPresent([String].self, forKey: .removed) ?? []
        more = try row.decodeIfPresent(Bool.self, forKey: .more) ?? false
    }

    /// Every contact it names.
    public var named: Set<String> { Set(added + changed + removed) }
}
