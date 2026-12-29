// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import OutwrightClient

/// What went wrong with an account's synchronisation, in the owner's terms. Never server text.
public enum SyncProblem: Equatable, Sendable {
    case signIn, unreachable, encryption, keychain, storage, server
    /// A sign-in in the browser is gone: only the owner, signing in again, brings it back.
    case signInAgain
    /// An account that signs in in the browser and never has on this device: it came from another.
    case signInFirst
    /// A password account whose password was never entered on this device.
    case passwordFirst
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
    /// The server's certificate doesn't verify: nothing was sent to it.
    case certificate
    /// The server's name doesn't exist.
    case unknownHost
    /// The server sent data before the connection was encrypted (someone in the middle, maybe):
    /// nothing was sent to it.
    case insecure
    /// The server asked to wait (it is busy or throttling): the engine tries again by itself.
    case busy

    /// The problem a failure's code names, as the engine's journal keeps it (`imap.…`, `smtp.…`,
    /// `graph.…`, `no_password`, …); nil for one that worked (`""`). A failure the engine classes
    /// as a refused sign-in (`failure`) is the sign-in problem whatever its code, unless the code
    /// names a sign-in problem of its own.
    public init?(code: String, failure: FailureClass = .none) {
        guard !code.isEmpty else { return nil }
        let parts = code.split(separator: ".").map(String.init)
        let head = parts.first ?? ""
        let kind = parts.count > 1 ? parts[1] : ""
        let named: SyncProblem
        if let problem = Self.byHead[head] ?? Self.byKind[head + "." + kind] {
            named = problem
        } else if head == "jmap" || head == "dav", kind == "status" {
            let status = parts.count > 2 ? parts[2] : ""
            named = status == "429" || status == "503" ? .busy : .server
        } else {
            named = .server
        }
        if head == "imap", kind == "unavailable", parts.count > 2, parts[2] == "serverbug" {
            // The server failing on its own side may last: no ask to wait.
            self = .server
        } else if failure == .signIn, !Self.ofSignIn.contains(named) {
            self = .signIn
        } else {
            self = named
        }
    }

    /// The problems that are a sign-in's own.
    private static let ofSignIn: Set<SyncProblem> = [.signIn, .signInAgain, .signInFirst, .noPassword, .passwordFirst]

    /// The problems a code's first part names whatever follows it.
    private static let byHead: [String: SyncProblem] = [
        "needs_sign_in": .signInAgain, "sign_in_needed": .signInAgain, "never_signed_in": .signInFirst,
        "no_password": .noPassword, "no_password_yet": .passwordFirst,
        "secrets": .keychain, "store": .storage
    ]

    /// The problems a code's first two parts name.
    private static let byKind: [String: SyncProblem] = [
        "imap.authentication_failed": .signIn, "smtp.authentication_failed": .signIn, "graph.unauthorized": .signIn,
        "jmap.auth": .signIn, "dav.unauthorized": .signIn, "smtp.auth_setup": .server,
        "smtp.encryption_required": .encryption,
        "graph.mail_blocked": .mailBlocked,
        "imap.starttls_not_offered": .encryption, "smtp.starttls_not_offered": .encryption,
        "imap.certificate": .certificate, "smtp.certificate": .certificate, "jmap.certificate": .certificate,
        "graph.certificate": .certificate, "dav.certificate": .certificate, "oauth.certificate": .certificate,
        "imap.unknown_host": .unknownHost, "smtp.unknown_host": .unknownHost, "jmap.unknown_host": .unknownHost,
        "graph.unknown_host": .unknownHost, "dav.unknown_host": .unknownHost, "oauth.unknown_host": .unknownHost,
        "imap.data_before_tls": .insecure, "smtp.data_before_tls": .insecure,
        "imap.net": .unreachable, "smtp.net": .unreachable, "graph.net": .unreachable, "oauth.transport": .unreachable,
        "dav.net": .unreachable, "jmap.net": .unreachable,
        "graph.throttled": .busy, "imap.unavailable": .busy
    ]

    /// The problem of a send the journal keeps: one refused for good (class `refused`) is a
    /// message back in Drafts; one to be tried again is what its code names.
    public init?(send entry: JournalEntry) {
        guard !entry.code.isEmpty else { return nil }
        if entry.failure == .refused {
            self = .notSent
        } else {
            self.init(code: entry.code, failure: entry.failure)
        }
    }

    /// A short reason, in the interface's language, naming the device the app runs on.
    var reason: String {
        switch self {
        case .signIn: L10n.string("Sign-in failed")
        case .signInAgain: L10n.string("Sign in again to keep getting mail")
        case .signInFirst:
            L10n.string(
                DeviceKind.naming("The account uses OAuth, so you must sign in once on this phone. Tap to sign in."))
        case .passwordFirst:
            L10n.string(DeviceKind.naming("The account needs its password once on this phone. Tap to enter it."))
        case .unreachable: L10n.string("Can't reach the server")
        case .encryption: L10n.string("The server doesn't offer encryption")
        case .keychain: L10n.string("The password couldn't be read")
        case .noPassword: L10n.string(DeviceKind.naming("No password on this phone. Enter it again."))
        case .storage: L10n.string(DeviceKind.naming("Mail couldn't be saved on this phone"))
        case .server: L10n.string("The server answered with an error")
        case .phoneContacts: L10n.string(DeviceKind.naming("Contacts couldn't be saved to the iPhone"))
        case .notSent: L10n.string("A message wasn't sent. It's in Drafts.")
        case .mailBlocked: L10n.string("Your organization doesn't allow this app to use mail")
        case .contacts: L10n.string("Contacts couldn't be synced")
        case .calendar: L10n.string("The calendar couldn't be synced")
        case .certificate: L10n.string("The server's certificate can't be verified")
        case .unknownHost: L10n.string("The server wasn't found")
        case .insecure: L10n.string("The connection to the server isn't safe")
        case .busy: L10n.string("The server is busy. Trying again shortly.")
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
