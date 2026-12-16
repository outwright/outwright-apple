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
    }

    private(set) var list: [Account] = []
    /// The settings as the engine keeps them, by key (`notifications.<account>`, `signature.<account>`, …).
    var settings: [String: JSONValue] = [:]
    /// Whether this build offers push at all; each account's push.
    var pushOffered = false
    var push: [String: Push] = [:]
    /// The APNs token the engine was given, base64.
    private(set) var token: String?
    /// `push.enable` fails with this code, by account; `no_device_token` until a token came, when set.
    var enableFails: [String: String] = [:]
    /// `push.disable` fails with this code, by account, though push is off after it, as the engine
    /// forgets the subscription whatever the servers answer.
    var disableFails: [String: String] = [:]
    var needsToken = true
    /// The journal, newest first, as `diagnostics.journal` answers it.
    var journal: [JSONValue] = []
    /// The accounts with a send tried that waits in the queue to be tried again.
    var sendsTried: Set<String> = []
    /// Attention items a test adds to an account beside the journal's (a module's, such as OpenPGP's).
    var extraAttention: [String: [JSONValue]] = [:]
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
    /// What each account's IMAP server says it runs (`accounts.software`), by account.
    var software: [String: (name: String, version: String)] = [:]
    /// How many reads of an account's software answer nothing yet, the servers being asked after
    /// them (`checking`), before one answers `software`.
    var softwareChecking: [String: Int] = [:]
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
    private(set) var log: [String] = []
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
        let params = request.params
        switch request.command {
        case "accounts.list":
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
        case "accounts.software":
            guard let id = params["account"], account(id) != nil else { return [ScriptedEngine.error("not_found")] }
            if let left = softwareChecking[id], left > 0 {
                softwareChecking[id] = left - 1
                return result([
                    "mail": .object([:]), "calendars": .object([:]), "contacts": .object([:]), "checking": .bool(true)
                ])
            }
            let mail = software[id].map { JSONValue.object(["name": .string($0.name), "version": .string($0.version)]) }
            return result(["mail": mail ?? .object([:]), "calendars": .object([:]), "contacts": .object([:])])
        case "accounts.discover":
            let server = { (host: String, port: Int) in
                JSONValue.object(["host": .string(host), "port": .number(Double(port)), "security": .string("tls")])
            }
            var found: [String: JSONValue] = [
                "imap": server(discovered.imap, 993), "smtp": server(discovered.smtp, 465),
                "guessed": .bool(discovered.guessed)
            ]
            if let calDAV = discoveredDAV.calDAV { found["caldav"] = .string(calDAV) }
            if let cardDAV = discoveredDAV.cardDAV { found["carddav"] = .string(cardDAV) }
            if !discoveredOutside.isEmpty { found["outside"] = .array(discoveredOutside.map(JSONValue.string)) }
            found["provider"] = .string(discoveredProvider ?? "standard")
            return result(found)
        case "accounts.provider":
            let domain = (params["email"] ?? "").split(separator: "@").last.map(String.init)?.lowercased() ?? ""
            let provider = providers[domain] ?? "standard"
            return result([
                "provider": .string(provider),
                "oauth": .bool(provider != "standard" && !passwordProviders.contains(provider))
            ])
        case "accounts.add": return add(params, chosen: chosen)
        case "accounts.signin": return signIn(params)
        case "accounts.dav_lookup": return result(["account": .string(params["account"] ?? "")])
        case "push.status": return pushStatus(params["account"])
        case "push.token":
            guard pushOffered else { return [ScriptedEngine.error("push_not_offered")] }
            token = params["token"]
            return result([:])
        case "push.included":
            guard pushOffered else { return [ScriptedEngine.error("push_not_offered")] }
            let changed = pushIncluded != params["included"]
            pushIncluded = params["included"]
            var answer: [String: JSONValue] = ["included": .bool(params["included"] == "yes")]
            if includedAnswersChanged { answer["changed"] = .bool(changed) }
            return result(answer)
        case "push.enable": return pushSwitch(params["account"] ?? "", on: true)
        case "push.disable": return pushSwitch(params["account"] ?? "", on: false)
        case "push.renew":
            guard pushOffered else { return [ScriptedEngine.error("push_not_offered")] }
            return result([:])
        case "diagnostics.journal":
            let limit = Int(params["limit"] ?? "") ?? 100
            return result(["entries": .array(Array(journal.prefix(limit)))])
        case "diagnostics.export":
            return result(["archive": .string(Data(report.utf8).base64EncodedString())])
        case "sync.reminders_again":
            return result([:])
        default:
            return nil
        }
    }

    /// What needs the owner's attention about the account, as the engine works it out from the
    /// journal and the queue: its newest mail sync failed (`mail.failed`); its newest send was
    /// refused for good (`send.failed`, not retryable), or failed while a send it tried waits
    /// (`sendsTried`) to be tried again.
    func attention(of account: String) -> [JSONValue] {
        let entries = journal.filter { $0["account"]?.string == account }
        var items: [JSONValue] = []
        if let mail = entries.first(where: { $0["area"]?.string == "mail" }), let code = mail["code"]?.string,
            !code.isEmpty {
            items.append(.object(["id": .string("mail.failed"), "code": .string(code)]))
        }
        if let send = entries.first(where: { $0["area"]?.string == "send" }), let code = send["code"]?.string,
            !code.isEmpty {
            let retryable = send["retryable"]?.bool ?? false
            if !retryable {
                items.append(.object(["id": .string("send.failed"), "code": .string(code)]))
            } else if sendsTried.contains(account) {
                items.append(.object(["id": .string("send.failed"), "code": .string(code), "retryable": .bool(true)]))
            }
        }
        return items
    }

    /// A journal entry, newest first: `area` `mail`, `send`, …; `code` `""` when it worked.
    mutating func note(_ account: String, area: String, code: String = "", retryable: Bool = true) {
        let entry: JSONValue = .object([
            "time": .string(Date().ISO8601Format()), "account": .string(account), "area": .string(area),
            "code": .string(code), "retryable": .bool(retryable)
        ])
        journal.insert(entry, at: 0)
    }

    private func result(_ members: [String: JSONValue]) -> [JSONValue] {
        [ScriptedEngine.result(.object(members))]
    }

    static func row(_ account: Account) -> JSONValue {
        var sync: [String: JSONValue] = ["pending": .number(0)]
        if let state = account.state { sync["state"] = .string(state) }
        if !account.failingArea.isEmpty {
            sync["area"] = .string(account.failingArea)
            sync["code"] = .string(account.failingCode)
        }
        return .object([
            "id": .string(account.id), "name": .string(account.name), "sender_name": .string(account.senderName),
            "initials": .string(account.initials), "address": .string(account.address),
            "provider": .string(account.provider), "color": .number(Double(account.color)), "sync": .object(sync),
            "senders": .array(account.senders.map { .object(["address": .string($0), "name": .string("")]) })
        ])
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
            "mail_via": .string(account.mailVia), "calendars_via": .string(account.calendarsVia), "contacts_via": .string(account.contactsVia),
            "jmap_offered": .bool(account.jmapOffered), "use_jmap": .bool(account.useJMAP)
        ])
    }

    /// `accounts.set`: the names, the password (it must be the account's) and the DAV addresses given,
    /// all or none (a typed address replaces one waiting; blank where one was turns the side off). A
    /// blank address whose side has unsent changes is the owner's choice first.
    private mutating func set(_ params: [String: String], chosen: Bool) -> [JSONValue] {
        guard let id = params["account"], let found = account(id) else { return [ScriptedEngine.error("not_found")] }
        if params["password"] != nil, params["password"] != password { return [ScriptedEngine.error("sign_in_needed")] }
        for key in ["caldav", "carddav"] {
            if let url = params[key], !url.isEmpty, !url.hasPrefix("https://") { return [ScriptedEngine.error("invalid_input")] }
        }
        var report: [String: JSONValue] = [:]
        let lost = unsent[id] ?? (0, 0)
        if params["caldav"] == "", !found.calDAV.isEmpty, lost.events > 0 { report["unsent_calendars"] = .number(Double(lost.events)) }
        if params["carddav"] == "", !found.cardDAV.isEmpty, lost.contacts > 0 { report["unsent_contacts"] = .number(Double(lost.contacts)) }
        if !report.isEmpty, !chosen {
            return [ScriptedEngine.error("owner_choice", "Change the account?", payload: .object(report))]
        }
        if let name = params["name"] { change(id) { $0.name = name.isEmpty ? $0.address : name } }
        if let name = params["sender_name"] { change(id) { $0.senderName = name } }
        if let initials = params["initials"] { change(id) { $0.initials = initials } }
        if let url = params["caldav"] { davSet(id, true, url) }
        if let url = params["carddav"] { davSet(id, false, url) }
        if let use = params["use_jmap"] { change(id) { $0.useJMAP = use == "yes" } }
        return result(["account": account(id).map(Self.details) ?? .null])
    }

    private mutating func davSet(_ id: String, _ calendars: Bool, _ url: String) {
        change(id) { found in
            if calendars {
                let had = !found.calDAV.isEmpty || !found.calDAVWaiting.isEmpty || found.calDAVOff
                found.calDAV = url
                found.calDAVWaiting = ""
                found.calDAVOff = url.isEmpty && had
            } else {
                let had = !found.cardDAV.isEmpty || !found.cardDAVWaiting.isEmpty || found.cardDAVOff
                found.cardDAV = url
                found.cardDAVWaiting = ""
                found.cardDAVOff = url.isEmpty && had
            }
        }
    }

    /// `accounts.dav_confirm`: a yes uses the waiting address, a no drops it (off when none is left).
    private mutating func davConfirm(_ params: [String: String]) -> [JSONValue] {
        guard let id = params["account"], account(id) != nil else { return [ScriptedEngine.error("not_found")] }
        let yes = params["yes"] == "yes" || params["yes"] == "true"
        change(id) { found in
            if params["kind"] == "calendars" {
                if yes { found.calDAV = found.calDAVWaiting } else { found.calDAVOff = found.calDAV.isEmpty }
                found.calDAVWaiting = ""
            } else {
                if yes { found.cardDAV = found.cardDAVWaiting } else { found.cardDAVOff = found.cardDAV.isEmpty }
                found.cardDAVWaiting = ""
            }
        }
        return result(["account": account(id).map(Self.details) ?? .null])
    }

    /// `accounts.add`: servers it finds outside the domain are the owner's choice first; then the
    /// password must be the servers' one.
    private mutating func add(_ params: [String: String], chosen: Bool) -> [JSONValue] {
        let email = params["email"] ?? ""
        if params["imap"] == nil, !outsideHosts.isEmpty, !chosen {
            return [
                ScriptedEngine.error(
                    "owner_choice", "Send the password to these servers?",
                    payload: .object(["hosts": .array(outsideHosts.map(JSONValue.string))]))
            ]
        }
        guard params["password"] == password else { return [ScriptedEngine.error("sign_in_needed")] }
        let id = UUID().uuidString.lowercased()
        added(id, email)
        change(id) { found in
            if let name = params["sender_name"], !name.isEmpty { found.senderName = name }
            if let user = params["user"], !user.isEmpty { found.user = user }
            found.calDAV = params["caldav"] ?? ""
            found.cardDAV = params["carddav"] ?? ""
        }
        return result(["account": account(id).map(Self.row) ?? .null])
    }

    /// `accounts.signin`: the provider's account, added, or the one of that address signed in again.
    private mutating func signIn(_ params: [String: String]) -> [JSONValue] {
        let email = params["email"] ?? ""
        if let found = list.first(where: { $0.address.lowercased() == email.lowercased() }) {
            change(found.id) { $0.state = "synced" }
            return result(["account": account(found.id).map(Self.row) ?? .null])
        }
        let id = UUID().uuidString.lowercased()
        added(id, email.isEmpty ? "someone@example.org" : email)
        change(id) { found in
            found.provider = params["provider"] ?? "standard"
            found.auth = "oauth"
        }
        return result(["account": account(id).map(Self.row) ?? .null])
    }

    private func pushStatus(_ only: String?) -> [JSONValue] {
        let rows = list.filter { only == nil || $0.id == only }.map { found -> JSONValue in
            let state = push[found.id] ?? Push()
            return .object([
                "account": .string(found.id), "enabled": .bool(state.enabled),
                "guide": .string(state.guide), "address": .string(state.address),
                "address_active": .bool(state.addressActive), "address_dropped": .bool(state.addressDropped)
            ])
        }
        return result(["offered": .bool(pushOffered), "accounts": .array(rows)])
    }

    private mutating func pushSwitch(_ id: String, on: Bool) -> [JSONValue] {
        log.append("\(on ? "push.enable" : "push.disable") \(id)")
        guard pushOffered else { return [ScriptedEngine.error("push_not_offered")] }
        guard account(id) != nil else { return [ScriptedEngine.error("not_found")] }
        if on {
            if needsToken, token == nil { return [ScriptedEngine.error("no_device_token")] }
            if let code = enableFails[id] { return [ScriptedEngine.error(code)] }
            // The servers are asked only here: none of the account's offers push.
            if !(push[id] ?? Push()).offered { return [ScriptedEngine.error("push_unsupported")] }
        }
        push[id, default: Push()].enabled = on
        if !on, let code = disableFails[id] { return [ScriptedEngine.error(code)] }
        return result(["account": .string(id), "enabled": .bool(on)])
    }

    // MARK: - The settings control

    /// The gate's rules of every account, as the daemon lists them after the settings: send with
    /// drafts among its choices, delete without; ask unless set.
    private var gateFields: [JSONValue] {
        list.flatMap { account in
            ["send", "delete"].map { kind -> JSONValue in
                let key = "gate.\(account.id).\(kind)"
                let values = kind == "send" ? ["ask", "always", "drafts", "never"] : ["ask", "always", "never"]
                var field: [String: JSONValue] = [
                    "key": .string(key), "title": .string("Agents may \(kind)"), "group": .string("Agents"),
                    "account": .string(account.id), "control": .string("select"),
                    "choices": .array(values.map { .object(["value": .string($0), "title": .string($0)]) }),
                    "value": settings[key] ?? .string("ask")
                ]
                if let until = gateUntil[key] { field["until"] = .string(until) }
                return .object(field)
            }
        }
    }

    /// The engine's settings of what mail is kept here, as the daemon registers them: the sync
    /// window and fetching ahead, each with its default and, for a select, its choices.
    static let mailKept: [(key: String, choices: [String], value: JSONValue)] = [
        ("sync_window_days", ["7", "14", "30", "60", "90", "180", "365", "730", "1825", "3650"], .string("90")),
        ("fetch_ahead", [], .bool(true)),
        ("fetch_ahead_metered", [], .bool(true)),
        ("fetch_ahead_message_mb", ["1", "2", "5", "10", "25", "50", "64"], .string("10")),
        ("fetch_ahead_total_mb", ["256", "512", "1024", "2048", "5120", "10240", "20480", "51200"], .string("2048"))
    ]

    /// The mail-kept settings' fields, as the snapshot lists them among the engine's own.
    private var mailKeptFields: [JSONValue] {
        Self.mailKept.map { kept in
            .object([
                "key": .string(kept.key), "title": .string(kept.key), "group": .string("Mail"),
                "control": .string(kept.choices.isEmpty ? "toggle" : "select"),
                "choices": .array(kept.choices.map { .object(["value": .string($0), "title": .string($0)]) }),
                "value": settings[kept.key] ?? kept.value
            ])
        }
    }

    /// Why the daemon does not take the value for a mail-kept setting; nil when it does.
    private func mailKeptInvalid(_ key: String, _ value: JSONValue) -> String? {
        guard let kept = Self.mailKept.first(where: { $0.key == key }) else { return nil }
        if kept.choices.isEmpty { return value.bool == nil ? "the value is a bool" : nil }
        return kept.choices.contains(value.string ?? "") ? nil : "the value is not among the choices"
    }

    /// The answer to a settings control request (`settings.get`, `settings.set`, `settings.reset`).
    mutating func settingsAnswer(_ request: JSONValue) -> JSONValue {
        switch request["operation"]?.string {
        case "settings.set":
            let key = request["key"]?.string ?? ""
            log.append("set \(key)")
            if let code = refusedSettings[key] { return ScriptedEngine.settingsRefusal(code) }
            let value = request["value"] ?? .null
            if let reason = mailKeptInvalid(key, value) { return ScriptedEngine.settingsInvalid(reason) }
            settings[key] = value
            gateUntil[key] = nil
            return .object(["value": value])
        case "settings.reset":
            let key = request["key"]?.string ?? ""
            settings[key] = nil
            return .object(["value": .null])
        default:
            let kept = Set(Self.mailKept.map(\.key))
            let fields = settings.keys.filter { !$0.hasPrefix("gate.") && !kept.contains($0) }.sorted().map { key -> JSONValue in
                let account = list.first { key.hasSuffix(".\($0.id)") }?.id
                var field: [String: JSONValue] = [
                    "key": .string(key), "title": .string(key), "group": .string(account == nil ? "General" : "Accounts"),
                    "control": .string(settings[key]?.bool == nil ? "text" : "toggle"), "choices": .array([]),
                    "value": settings[key] ?? .null
                ]
                if let account { field["account"] = .string(account) }
                return .object(field)
            }
            return .object(["snapshot": .object(["fields": .array(mailKeptFields + fields + gateFields)])])
        }
    }
}
