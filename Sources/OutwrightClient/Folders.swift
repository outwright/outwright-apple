// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// A folder's kind (protocol.md, Mail); `other` for every kind this client does not know.
public enum MailFolderKind: String, Sendable, Hashable, Codable, CaseIterable {
    case inbox, drafts, sent, archive, trash, junk, other
}

/// One folder of `mail.folders`.
public struct MailFolder: Sendable, Hashable, Identifiable, Decodable {
    public var id: String
    public var account: String
    /// The folder's own name and its whole path, as the server has them (someone else's text).
    public var name: String
    public var path: String
    /// The folder it is directly under; nil at the top.
    public var parent: String?
    public var kind: MailFolderKind
    public var unread: Int
    public var favorite: Bool
    /// How the folder is synced; nil when the engine says not (or in a way this app does not know).
    public var sync: MailFolderSync?
    /// Whether its new mail alerts as the Inbox's does.
    public var alerts: Bool

    public init(
        id: String, account: String, name: String, path: String? = nil, parent: String? = nil,
        kind: MailFolderKind = .other, unread: Int = 0, favorite: Bool = false, sync: MailFolderSync? = nil,
        alerts: Bool = false
    ) {
        self.id = id
        self.account = account
        self.name = name
        self.path = path ?? name
        self.parent = parent
        self.kind = kind
        self.unread = unread
        self.favorite = favorite
        self.sync = sync
        self.alerts = alerts
    }

    enum CodingKeys: String, CodingKey { case id, account, name, path, parent, kind, unread, favorite, sync, alerts }

    public init(from decoder: any Decoder) throws {
        let folder = try decoder.container(keyedBy: CodingKeys.self)
        id = try folder.decode(String.self, forKey: .id)
        account = try folder.decodeIfPresent(String.self, forKey: .account) ?? ""
        name = try folder.decodeIfPresent(String.self, forKey: .name) ?? ""
        path = try folder.decodeIfPresent(String.self, forKey: .path) ?? name
        let parent = try folder.decodeIfPresent(String.self, forKey: .parent)
        self.parent = parent?.isEmpty == true ? nil : parent
        kind = MailFolderKind(rawValue: try folder.decodeIfPresent(String.self, forKey: .kind) ?? "") ?? .other
        unread = max(0, try folder.decodeIfPresent(Int.self, forKey: .unread) ?? 0)
        favorite = try folder.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        sync = MailFolderSync(rawValue: try folder.decodeIfPresent(String.self, forKey: .sync) ?? "")
        alerts = try folder.decodeIfPresent(Bool.self, forKey: .alerts) ?? false
    }
}

/// How a folder is synced (`mail.folder_sync`'s modes): kept up to date, synced when opened, or not
/// synced (reached by a search on the server).
public enum MailFolderSync: String, Sendable, Hashable, CaseIterable {
    case kept
    case onOpen = "on_open"
    case none
}

private struct Folders: Decodable, Sendable {
    let folders: [MailFolder]
}

extension EngineClient {
    /// Every account's folders, or one account's (`mail.folders`).
    public func folders(account: String? = nil) async throws(ClientError) -> [MailFolder] {
        try await call("mail.folders", account.map { ["account": $0] } ?? [:], as: Folders.self).value.folders
    }

    /// Makes the folder a favourite, or a favourite no more; the folder as it is then.
    @discardableResult
    public func setFavorite(_ folder: String, _ favorite: Bool) async throws(ClientError) -> MailFolder {
        try await call("mail.favorite", ["folder": folder, "on": favorite ? "yes" : "no"], as: MailFolder.self).value
    }

    /// Sets how the folder is synced and whether its new mail alerts, either or both
    /// (`mail.folder_sync`); the folder as it is then.
    @discardableResult
    public func setFolderSync(
        _ folder: String, mode: MailFolderSync? = nil, alerts: Bool? = nil
    ) async throws(ClientError) -> MailFolder {
        var params = ["folder": folder]
        if let mode { params["mode"] = mode.rawValue }
        if let alerts { params["alerts"] = alerts ? "yes" : "no" }
        return try await call("mail.folder_sync", params, as: MailFolder.self).value
    }

    /// Makes a folder in the account, at the top or under `parent` (`mail.folder_create`).
    public func createFolder(account: String, name: String, parent: String? = nil) async throws(ClientError)
        -> MailFolder {
        var params = ["account": account, "name": name]
        if let parent { params["parent"] = parent }
        return try await call("mail.folder_create", params, as: MailFolder.self).value
    }
}

/// A folder change refused and undone that the owner has not seen (`mail.folder_changes`).
public struct MailFolderRefusal: Sendable, Hashable, Identifiable, Decodable {
    /// What `mail.folder_refusal_dismiss` takes.
    public var id: String
    public var account: String
    /// The folder's name as the change gave it (the server's text, or the owner's).
    public var name: String
    /// The change never reached the server, rather than the server refusing it.
    public var gaveUp: Bool

    public init(id: String, account: String, name: String, gaveUp: Bool = false) {
        self.id = id
        self.account = account
        self.name = name
        self.gaveUp = gaveUp
    }

    enum CodingKeys: String, CodingKey {
        case id, account, name
        case gaveUp = "gave_up"
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        id = try row.decode(String.self, forKey: .id)
        account = try row.decodeIfPresent(String.self, forKey: .account) ?? ""
        name = try row.decodeIfPresent(String.self, forKey: .name) ?? ""
        gaveUp = try row.decodeIfPresent(Bool.self, forKey: .gaveUp) ?? false
    }
}

/// `mail.folder_changes`: the accounts with a folder change waiting for the server, which take no
/// other folder change until it has gone, and the refusals not seen.
public struct MailFolderChanges: Sendable, Hashable, Decodable {
    public var waiting: Set<String>
    public var refused: [MailFolderRefusal]

    public init(waiting: Set<String> = [], refused: [MailFolderRefusal] = []) {
        self.waiting = waiting
        self.refused = refused
    }

    enum CodingKeys: String, CodingKey { case waiting, refused }

    public init(from decoder: any Decoder) throws {
        let answer = try decoder.container(keyedBy: CodingKeys.self)
        waiting = Set(try answer.decodeIfPresent([String].self, forKey: .waiting) ?? [])
        refused = try answer.decodeIfPresent([MailFolderRefusal].self, forKey: .refused) ?? []
    }
}

/// What deleting a folder takes, as `mail.folder_delete`'s `owner_choice` reports it.
public struct MailFolderDeletion: Sendable, Hashable {
    /// The messages the folder and its subfolders hold on the server; nil when it couldn't be asked.
    public var messages: Int?

    public init(messages: Int?) {
        self.messages = messages
    }

    /// The deletion an `owner_choice` reports; nil for any other error.
    public init?(_ error: ClientError) {
        guard let choice = error.ownerChoice else { return nil }
        if case .number(let count)? = choice.report?["messages"], let whole = Int(exactly: count.rounded(.down)) {
            messages = max(0, whole)
        } else {
            messages = nil
        }
    }
}

private struct FolderID: Decodable, Sendable {
    let id: String
}

extension EngineClient {
    /// Renames the folder where it stands (`mail.folder_rename`).
    @discardableResult
    public func renameFolder(_ id: String, name: String) async throws(ClientError) -> MailFolder {
        try await call("mail.folder_rename", ["id": id, "name": name], as: MailFolder.self).value
    }

    /// Moves the folder under `parent`, or to the top (`mail.folder_move`).
    @discardableResult
    public func moveFolder(_ id: String, parent: String?) async throws(ClientError) -> MailFolder {
        var params = ["id": id]
        if let parent { params["parent"] = parent }
        return try await call("mail.folder_move", params, as: MailFolder.self).value
    }

    /// Deletes the folder with its subfolders and their mail (`mail.folder_delete`). The owner's
    /// own connection is answered `owner_choice` first (`MailFolderDeletion`); `chosen` is the
    /// owner's yes to it.
    public func deleteFolder(_ id: String, chosen: Bool = false) async throws(ClientError) {
        _ = try await call("mail.folder_delete", ["id": id], chosen: chosen, as: FolderID.self)
    }

    /// The folder changes waiting and refused, of an account or of every one (`mail.folder_changes`).
    public func folderChanges(account: String? = nil) async throws(ClientError) -> MailFolderChanges {
        try await call("mail.folder_changes", account.map { ["account": $0] } ?? [:], as: MailFolderChanges.self).value
    }

    /// Forgets a refusal the owner has seen (`mail.folder_refusal_dismiss`).
    public func dismissFolderRefusal(_ id: String) async throws(ClientError) {
        _ = try await call("mail.folder_refusal_dismiss", ["id": id], as: FolderID.self)
    }
}
