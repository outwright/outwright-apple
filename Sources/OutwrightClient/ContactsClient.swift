// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

private struct Contacts: Decodable, Sendable {
    let contacts: [ContactRow]
}

private struct OneContact: Decodable, Sendable {
    let contact: ContactRow
}

private struct Books: Decodable, Sendable {
    let books: [AddressBookRow]
}

private struct Photo: Decodable, Sendable {
    let data: String?
}

private struct Count: Decodable, Sendable {
    let count: Int
}

private struct Nothing: Decodable, Sendable {}

extension EngineClient {
    /// The most contacts one list reads, every page of it.
    static let contactListLimit = 20_000

    /// The Contacts tab's list (`contacts.list`): the contacts of `books` (nil: every book) whose
    /// name, organisation or address holds `query`, every page.
    public func contacts(books: [String]? = nil, query: String = "") async throws(ClientError) -> [ContactRow] {
        var params = ["limit": "500"]
        if let books {
            // Not one book chosen shows none.
            guard !books.isEmpty else { return [] }
            params["books"] = books.joined(separator: ",")
        }
        if !query.isEmpty { params["query"] = query }
        return try await allContacts(params)
    }

    /// The first `limit` contacts of the Contacts tab's list, one page: shown while the rest is read.
    public func firstContacts(
        books: [String]? = nil, query: String = "", limit: Int
    ) async throws(ClientError) -> [ContactRow] {
        var params = ["limit": String(max(limit, 1))]
        if let books {
            guard !books.isEmpty else { return [] }
            params["books"] = books.joined(separator: ",")
        }
        if !query.isEmpty { params["query"] = query }
        return try await call("contacts.list", params, as: Contacts.self).value.contacts
    }

    /// The contacts holding an address, in any case (`contacts.list` with `email`).
    public func contacts(withEmail email: String) async throws(ClientError) -> [ContactRow] {
        try await allContacts(["email": email, "limit": "500"])
    }

    private func allContacts(_ params: [String: String]) async throws(ClientError) -> [ContactRow] {
        var page = try await call("contacts.list", params, as: Contacts.self)
        var found = page.value.contacts
        while let next = page.next, found.count < Self.contactListLimit {
            page = try await call("contacts.list", cursor: next, as: Contacts.self)
            found += page.value.contacts
        }
        return Array(found.prefix(Self.contactListLimit))
    }

    /// Contacts a search finds by name, organisation, address or number (`contacts.search`).
    public func searchContacts(_ query: String, limit: Int = 20) async throws(ClientError) -> [ContactRow] {
        try await call("contacts.search", ["query": query, "limit": String(min(max(limit, 1), 100))], as: Contacts.self)
            .value.contacts
    }

    /// One contact whole (`contacts.get`); nil when it is gone.
    public func contact(_ id: String) async throws(ClientError) -> ContactRow? {
        do {
            return try await call("contacts.get", ["id": id], as: OneContact.self).value.contact
        } catch .engine(code: "not_found", _, _) {
            return nil
        }
    }

    /// Every account's address books (`contacts.books`).
    public func addressBooks() async throws(ClientError) -> [AddressBookRow] {
        try await call("contacts.books", as: Books.self).value.books
    }

    /// Stores what the editor saves (`contacts.save`); the contact as it is now.
    public func saveContact(_ save: ContactSave) async throws(ClientError) -> ContactRow {
        try await call("contacts.save", save.params, as: OneContact.self).value.contact
    }

    /// Deletes the contact (`contacts.delete`); it is hidden at once.
    public func deleteContact(_ id: String) async throws(ClientError) {
        _ = try await call("contacts.delete", ["id": id], as: Nothing.self)
    }

    /// Keeps the owner's version over the server's newer card, or the server's (`contacts.resolve`).
    public func resolveContact(_ id: String, keepMine: Bool) async throws(ClientError) {
        _ = try await call("contacts.resolve", ["id": id, "keep": keepMine ? "mine" : "theirs"], as: Nothing.self)
    }

    /// Gives up the owner's change the server did not take (`contacts.discard_failed`).
    public func discardFailedContactChange(_ id: String) async throws(ClientError) {
        _ = try await call("contacts.discard_failed", ["id": id], as: Nothing.self)
    }

    /// Sends the photo the server did not take once more (`contacts.retry_photo`).
    public func retryContactPhoto(_ id: String) async throws(ClientError) {
        _ = try await call("contacts.retry_photo", ["id": id], as: Nothing.self)
    }

    /// The contact's photo (`contacts.photo`), nil for none; `fetch` asks a server keeping photos
    /// apart first (the card opened).
    public func contactPhoto(_ id: String, fetch: Bool = false) async throws(ClientError) -> Data? {
        var params = ["id": id]
        if fetch { params["fetch"] = "yes" }
        let text = try await call("contacts.photo", params, as: Photo.self).value.data ?? ""
        guard !text.isEmpty else { return nil }
        guard let data = Data(base64Encoded: text) else { throw .malformed }
        return data
    }

    /// How many of the account's contact changes are not on the server yet (`contacts.pending`).
    public func pendingContactChanges(account: String) async throws(ClientError) -> Int {
        try await call("contacts.pending", ["account": account], as: Count.self).value.count
    }

    /// The account's calendars or contacts were turned back on: their addresses are looked for
    /// again on the next refresh (`accounts.dav_lookup`).
    public func lookForDAVAgain(account: String) async throws(ClientError) {
        _ = try await call("accounts.dav_lookup", ["account": account], as: Nothing.self)
    }
}
