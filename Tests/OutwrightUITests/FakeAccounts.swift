// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes

/// The engine's accounts, their settings, push and journal for the screens' tests, held in memory
/// and answered as `protocol.md` has the commands (Accounts, Settings control, Push,
/// Diagnostics, `sync.reminders_again`): just enough for the screens to be driven, and nothing the
/// engine decides beyond what a test sets.
struct FakeAccounts: Sendable {
    struct Account: Sendable {
        var id: String
        var address: String
        var name: String
        var senderName = ""
        var initials = ""
        var provider = "standard"
        var color = 0
        var state: String? = "synced"
        /// The part failing now and its code, as `accounts.list`'s `sync` gives them; "" for none.
        var failingArea = ""
        var failingCode = ""
        var user: String
        var auth = "password"
        var imapHost = "imap.example.org"
        var smtpHost = "smtp.example.org"
        var calDAV = ""
        var calDAVWaiting = ""
        var calDAVOff = false
        var cardDAV = ""
        var cardDAVWaiting = ""
        var cardDAVOff = false
        var mailVia = "imap"
        var calendarsVia = "calDAV"
        /// The extra addresses the account sends from.
        var senders: [String] = []
        var contactsVia = "cardDAV"
        /// Whether the server offers JMAP, and the owner's Use JMAP.
        var jmapOffered = false
        var useJMAP = true
        /// Whether its servers offer a sign-in on their own page, or it signs in that way now.
        var serverSignIn = false
        /// Turned off on this device (`accounts.set_off`).
        var off = false
    }

    /// One account's push, as `push.status` answers it; `offered` is whether its server offers push,
    /// which only `push.enable` asks.
    struct Push: Sendable {
        var offered = true
        var enabled = false
        var guide = ""
        var address = ""
        var addressActive = false
        var addressDropped = false
        /// Whether its push wakes the phone for the alerting folders too.
        var folders = true
    }

    private(set) var list: [Account] = []
    /// The settings as the engine keeps them, by key (`notifications.<account>`, `signature.<account>`, …).
    var settings: [String: JSONValue] = [:]
    /// Whether this build offers push at all; each account's push.
    var pushOffered = false
    var push: [String: Push] = [:]
    /// The APNs token the engine was given, base64.
    var token: String?
    /// `push.enable` fails with this code, by account; `no_device_token` until a token came, when set.
    var enableFails: [String: String] = [:]
    /// `push.disable` fails with this code, by account, though push is off after it, as the engine
    /// forgets the subscription whatever the servers answer.
    var disableFails: [String: String] = [:]
    var needsToken = true
    /// Switches (account, on) answered at once and carried out behind, and those waiting for the token.
    var pendingPush: [(String, Bool)] = []
    var awaitingToken: Set<String> = []
    /// The journal, newest first, as `diagnostics.journal` answers it.
    var journal: [JSONValue] = []
    /// The accounts with a send tried that waits in the queue to be tried again.
    var sendsTried: Set<String> = []
    /// Attention items a test adds to an account beside the journal's (a module's, such as OpenPGP's).
    var extraAttention: [String: [JSONValue]] = [:]
    /// Each account's automatic replies, as `accounts.autoreplies` answers them; an account without
    /// any answers path "none".
    var autoReplies: [String: [String: JSONValue]] = [:]
    /// Whether `accounts.list` carries each account's `attention`: a daemon from before it does not.
    var listsAttention = true
    /// What `diagnostics.export` answers, as text.
    var report = "Outwright engine diagnostics"
    /// The servers `accounts.discover` finds, and whether they are a guess.
    var discovered = (imap: "imap.example.org", smtp: "smtp.example.org", guessed: false)
    /// The calendars' and contacts' addresses `accounts.discover` finds.
    var discoveredDAV: (calDAV: String?, cardDAV: String?) = (nil, nil)
    /// The hosts `accounts.discover` says are outside the address's domain.
    var discoveredOutside: [String] = []
    /// Whether `accounts.discover` says the servers offer a sign-in by OAuth.
    var discoveredOAuth = false
    /// The providers `accounts.provider` names, by domain; any other is the owner's own server.
    var providers: [String: String] = [:]
    /// The providers whose accounts sign in with a password (not in the browser).
    var passwordProviders: Set<String> = []
    /// The provider `accounts.discover` says the address is with; nil says the owner's own server.
    var discoveredProvider: String?
    /// Hosts `accounts.add` asks the owner about before it adds (`owner_choice`), when it finds the servers.
    var outsideHosts: [String] = []
    /// The password the servers take; another is `sign_in_needed`.
    var password = "secret"
    /// Commands that fail with this code, by name.
    var failing: [String: String] = [:]
    /// The accounts being removed, as `accounts.list`'s `leaving` gives them.
    var leaving: [(id: String, address: String, deleted: Int, total: Int)] = []
    /// Accounts whose next `accounts.remove` is cut off (the app suspended): the account is left
    /// leaving, a tenth of its mail deleted, and the command fails.
    var cutRemovals: Set<String> = []
    /// The changes not on the server yet that blanking each account's calendars or contacts address
    /// loses, by account: `accounts.set` asks the owner first (`owner_choice`).
    var unsent: [String: (events: Int, contacts: Int)] = [:]
    /// What changed, in order: `set <key>` for a setting, `push.enable <account>` and
    /// `push.disable <account>` for push.
    var log: [String] = []
    /// What `push.included` was last told (`yes` or `no`), nil when never (a fresh store).
    var pushIncluded: String?
    /// Whether `push.included` answers `changed`; false is an engine older than it.
    var includedAnswersChanged = true
    /// Settings whose change the engine refuses with this code, by key.
    var refusedSettings: [String: String] = [:]
    /// The gate's timed leaves, as the snapshot gives them (RFC 3339), by rule key; setting the
    /// rule ends its leave.
    var gateUntil: [String: String] = [:]

    // MARK: - Making the accounts

    mutating func added(_ id: String, _ address: String) {
        list.append(Account(id: id, address: address, name: address, color: list.count % 8, user: address))
    }

    mutating func removed(_ id: String) {
        list.removeAll { $0.id == id }
        push[id] = nil
    }

    func account(_ id: String) -> Account? {
        list.first { $0.id == id }
    }

    mutating func change(_ id: String, _ body: (inout Account) -> Void) {
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        body(&list[index])
    }

    // MARK: - Answering

    /// The answer to a command of these areas; nil for any other command.
    mutating func answer(_ request: CommandRequest, chosen: Bool) -> [JSONValue]? {
        if let code = failing[request.command] { return [ScriptedEngine.error(code)] }
        if let answer = accountsAnswer(request, chosen: chosen) { return answer }
        if let answer = setupAnswer(request, chosen: chosen) { return answer }
        if let answer = pushAnswer(request) { return answer }
        return serviceAnswer(request)
    }

    /// The accounts on the phone: listed, read, changed and removed.
    private mutating func accountsAnswer(_ request: CommandRequest, chosen: Bool) -> [JSONValue]? {
        let params = request.params
        switch request.command {
        case "accounts.list": return listAnswer()
        case "accounts.get":
            guard let found = account(params["id"] ?? "") else { return [ScriptedEngine.error("not_found")] }
            return result(["account": Self.details(found)])
        case "accounts.set": return set(params, chosen: chosen)
        case "accounts.dav_confirm": return davConfirm(params)
        case "accounts.remove":
            guard let id = params["id"] else { return [ScriptedEngine.error("not_found")] }
            if leaving.contains(where: { $0.id == id }) {
                leaving.removeAll { $0.id == id }
                return result(["id": .string(id)])
            }
            guard let found = account(id) else { return [ScriptedEngine.error("not_found")] }
            removed(id)
            if cutRemovals.remove(id) != nil {
                leaving.append((id: id, address: found.address, deleted: 100, total: 1000))
                return [ScriptedEngine.error("accounts.remove_failed")]
            }
            return result(["id": .string(id)])
        case "accounts.reset":
            guard let id = params["id"], account(id) != nil else { return [ScriptedEngine.error("not_found")] }
            return result(["id": .string(id)])
        case "accounts.set_off":
            guard let id = params["account"], var found = account(id) else { return [ScriptedEngine.error("not_found")] }
            found.off = params["off"] == "yes"
            change(id) { $0.off = found.off }
            return result(["account": Self.details(found)])
        default: return nil
        }
    }

    /// Diagnostics and the reminders asked again.
    private func serviceAnswer(_ request: CommandRequest) -> [JSONValue]? {
        switch request.command {
        case "diagnostics.journal":
            let limit = Int(request.params["limit"] ?? "") ?? 100
            return result(["entries": .array(Array(journal.prefix(limit)))])
        case "diagnostics.export":
            return result(["archive": .string(Data(report.utf8).base64EncodedString())])
        case "sync.reminders_again":
            return result([:])
        default:
            return nil
        }
    }

    private func listAnswer() -> [JSONValue] {
        var answer: [String: JSONValue] = ["accounts": .array(list.map { account in
            var row = Self.row(account).objectMembers
            if listsAttention {
                row["attention"] = .array(attention(of: account.id) + (extraAttention[account.id] ?? []))
            }
            return .object(row)
        })]
        if !leaving.isEmpty {
            answer["leaving"] = .array(leaving.map {
                .object(["id": .string($0.id), "address": .string($0.address),
                    "deleted": .number(Double($0.deleted)), "total": .number(Double($0.total))])
            })
        }
        return result(answer)
    }

    /// What needs the owner's attention about the account, as the engine works it out from the
    /// journal and the queue: its newest mail sync failed (`mail.failed`); its newest send was
    /// refused for good (`send.failed`, class `refused`), or failed while a send it tried waits
    /// (`sendsTried`) to be tried again.
    func attention(of account: String) -> [JSONValue] {
        let entries = journal.filter { $0["account"]?.string == account }
        var items: [JSONValue] = []
        if let mail = entries.first(where: { $0["area"]?.string == "mail" }), let code = mail["code"]?.string,
            !code.isEmpty {
            let failure = mail["class"] ?? .string("")
            items.append(.object(["id": .string("mail.failed"), "code": .string(code), "class": failure]))
        }
        if let send = entries.first(where: { $0["area"]?.string == "send" }), let code = send["code"]?.string,
            !code.isEmpty {
            let failure = send["class"]?.string ?? ""
            if failure == "refused" {
                items.append(.object(["id": .string("send.failed"), "code": .string(code), "class": .string(failure)]))
            } else if sendsTried.contains(account) {
                items.append(.object([
                    "id": .string("send.failed"), "code": .string(code), "class": .string(failure),
                    "retryable": .bool(failure == "passing")
                ]))
            }
        }
        return items
    }

    /// A journal entry, newest first: `area` `mail`, `send`, …; `code` `""` when it worked, and its
    /// `class` (`passing`, `sign_in`, `refused`, `owner`), none for one that worked.
    mutating func note(_ account: String, area: String, code: String = "", failure: String = "passing") {
        let failure = code.isEmpty ? "" : failure
        let entry: JSONValue = .object([
            "time": .string(Date().ISO8601Format()), "account": .string(account), "area": .string(area),
            "code": .string(code), "class": .string(failure), "retryable": .bool(failure == "passing")
        ])
        journal.insert(entry, at: 0)
    }

    func result(_ members: [String: JSONValue]) -> [JSONValue] {
        [ScriptedEngine.result(.object(members))]
    }

    static func row(_ account: Account) -> JSONValue {
        var sync: [String: JSONValue] = ["pending": .number(0)]
        if let state = account.state { sync["state"] = .string(state) }
        if !account.failingArea.isEmpty {
            sync["area"] = .string(account.failingArea)
            sync["code"] = .string(account.failingCode)
        }
        var row: [String: JSONValue] = [
            "id": .string(account.id), "name": .string(account.name), "sender_name": .string(account.senderName),
            "initials": .string(account.initials), "address": .string(account.address),
            "provider": .string(account.provider), "color": .number(Double(account.color)), "sync": .object(sync),
            "senders": .array(account.senders.map { .object(["address": .string($0), "name": .string("")]) })
        ]
        if account.off { row["off"] = .bool(true) }
        return .object(row)
    }

    static func details(_ account: Account) -> JSONValue {
        let server = { (host: String, port: Int) in
            JSONValue.object(["host": .string(host), "port": .number(Double(port)), "security": .string("tls")])
        }
        return .object([
            "id": .string(account.id), "name": .string(account.name), "sender_name": .string(account.senderName),
            "initials": .string(account.initials), "address": .string(account.address),
            "provider": .string(account.provider), "color": .number(Double(account.color)),
            "user": .string(account.user), "auth": .string(account.auth),
            "imap": server(account.imapHost, 993), "smtp": server(account.smtpHost, 465),
            "caldav": .string(account.calDAV), "caldav_waiting": .string(account.calDAVWaiting),
            "caldav_off": .bool(account.calDAVOff), "carddav": .string(account.cardDAV),
            "carddav_waiting": .string(account.cardDAVWaiting), "carddav_off": .bool(account.cardDAVOff),
            "mail_via": .string(account.mailVia), "calendars_via": .string(account.calendarsVia),
            "contacts_via": .string(account.contactsVia),
            "jmap_offered": .bool(account.jmapOffered), "use_jmap": .bool(account.useJMAP),
            "server_sign_in": .bool(account.serverSignIn)
        ])
    }
}
