// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import OutwrightClient

/// What went wrong with an account's synchronisation, in the owner's terms. Never server text.
public enum SyncProblem: Equatable, Sendable {
    case signIn, unreachable, encryption, keychain, storage, server
    /// A sign-in in the browser is gone: only the owner, signing in again, brings it back.
    case signInAgain
    /// The phone holds no password for the account, so nothing was sent to the server.
    case noPassword
    /// Contacts couldn't be saved to (or removed from) the iPhone's Contacts.
    case phoneContacts
    /// A message was refused for good and is back in Drafts.
    case notSent
    /// The account's organization does not let the app use its mail: no sign-in puts it right.
    case mailBlocked
    /// The account's contacts didn't sync, while its mail did.
    case contacts
    /// The account's calendar didn't sync, while its mail did.
    case calendar

    /// The problem a failure's code names, as the engine's journal keeps it (`imap.…`, `smtp.…`,
    /// `graph.…`, `no_password`, …); nil for one that worked (`""`).
    public init?(code: String) {
        guard !code.isEmpty else { return nil }
        let parts = code.split(separator: ".").map(String.init)
        let head = parts.first ?? ""
        let kind = parts.count > 1 ? parts[1] : ""
        switch (head, kind) {
        case ("needs_sign_in", _), ("sign_in_needed", _): self = .signInAgain
        case ("no_password", _): self = .noPassword
        case ("imap", "authentication_failed"), ("smtp", "authentication_failed"), ("graph", "unauthorized"):
            self = .signIn
        case ("graph", "mail_blocked"): self = .mailBlocked
        case ("imap", "starttls_not_offered"), ("smtp", "starttls_not_offered"): self = .encryption
        case ("imap", "net"), ("smtp", "net"), ("graph", "net"), ("oauth", "transport"), ("dav", "net"):
            self = .unreachable
        case ("secrets", _): self = .keychain
        case ("store", _): self = .storage
        default: self = .server
        }
    }

    /// The problem of a send the journal keeps: one refused for good (`retryable` false) is a
    /// message back in Drafts; one to be tried again is what its code names.
    public init?(send entry: JournalEntry) {
        guard !entry.code.isEmpty else { return nil }
        if !entry.isRetryable {
            self = .notSent
        } else {
            self.init(code: entry.code)
        }
    }

    /// A short reason, in the interface's language.
    var reason: String {
        switch self {
        case .signIn: L10n.string("Sign-in failed")
        case .signInAgain: L10n.string("Sign in again to keep getting mail")
        case .unreachable: L10n.string("Can't reach the server")
        case .encryption: L10n.string("The server doesn't offer encryption")
        case .keychain: L10n.string("The password couldn't be read")
        case .noPassword: L10n.string(DeviceKind.naming("No password on this phone. Enter it again."))
        case .storage: L10n.string(DeviceKind.naming("Mail couldn't be saved on this phone"))
        case .server: L10n.string("The server refused")
        case .phoneContacts: L10n.string(DeviceKind.naming("Contacts couldn't be saved to the iPhone"))
        case .notSent: L10n.string("A message wasn't sent. It's in Drafts.")
        case .mailBlocked: L10n.string("Your organization doesn't allow this app to use mail")
        case .contacts: L10n.string("Contacts couldn't be synced")
        case .calendar: L10n.string("The calendar couldn't be synced")
        }
    }
}

/// One account's sync problem, for the banner.
public struct AccountProblem: Identifiable, Sendable, Equatable {
    /// The engine's id of the account.
    public var account: String
    public var problem: SyncProblem
    public var id: String { account }
}
