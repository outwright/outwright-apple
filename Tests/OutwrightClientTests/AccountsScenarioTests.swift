// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

private let accountID = "6f1c2e4a-8b3d-4c5e-9f20-1a2b3c4d5e6f"

private func server(_ host: String, _ port: Double, _ security: String) -> JSONValue {
    .object(["host": .string(host), "port": .number(port), "security": .string(security)])
}

private func accountJSON(_ id: String, name: String, state: String?, pending: Double = 0) -> JSONValue {
    var sync: [String: JSONValue] = ["pending": .number(pending)]
    if let state { sync["state"] = .string(state) }
    return .object([
        "id": .string(id), "name": .string(name), "address": .string("\(name.lowercased())@example.org"),
        "provider": .string("standard"), "sync": .object(sync)
    ])
}

private let detailsJSON = JSONValue.object([
    "id": .string(accountID), "name": .string("Work"), "sender_name": .string("Jo Smith"), "initials": .string("JS"),
    "address": .string("jo@example.org"), "provider": .string("standard"), "color": .number(3), "user": .string("jo"),
    "auth": .string("password"),
    "imap": server("imap.example.org", 993, "tls"), "smtp": server("smtp.example.org", 587, "starttls"),
    "caldav": .string("https://dav.example.org/cal/"), "caldav_waiting": .string(""), "caldav_off": .bool(false),
    "carddav": .string(""), "carddav_waiting": .string("https://elsewhere.example.net/card/"), "carddav_off": .bool(true),
    "mail_via": .string("jmap"), "calendars_via": .string("calDAV"), "contacts_via": .string("cardDAV")
])

private let rowJSON = JSONValue.object([
    "id": .string(accountID), "name": .string("Home"), "sender_name": .string("Jo Smith"), "initials": .string("H"),
    "address": .string("jo@example.org"), "provider": .string("standard"), "color": .number(2)
])

private let addressesJSON = JSONValue.object(["addresses": .array([.object([
    "address": .string("info@example.org"), "name": .string("Info"), "signature": .string("-- Info"),
    "ownSignature": .bool(true)
])])])

private extension JSONValue {
    var objectMembers: [String: JSONValue] {
        if case .object(let members) = self { return members }
        return [:]
    }
}

/// What a removal told, kept from any thread.
private final class Seen: Sendable {
    private let steps = Mutex<[RemoveProgress]>([])
    func add(_ step: RemoveProgress) { steps.withLock { $0.append(step) } }
    var all: [RemoveProgress] { steps.withLock { $0 } }
}

/// The accounts as the app reads and changes them through the engine: the list and what it says of
/// each, one account's settings and addresses, adding, removing and refreshing, and the build's values.
@Suite struct AccountsScenarioTests {
    @Test(.scenario) func theAccountsAndTheirSettings() async throws {
        let engine = ScriptedEngine()
        let client = try await started(engine)
        /// The commands the client sent since the step began.
        func sent(since before: Int) async -> [CommandRequest] { Array(await engine.commands.dropFirst(before)) }

        try await step("the list reads each account's colour and sync, an unknown state is none") {
            await engine.setScript { request, _ in
                guard request.command == "accounts.list" else { return [ScriptedEngine.error("unknown_command")] }
                var coloured = accountJSON(accountID, name: "Work", state: "synced", pending: 2).objectMembers
                coloured["color"] = .number(6)
                return [ScriptedEngine.result(.object(["accounts": .array([
                    .object(coloured), accountJSON("b", name: "Home", state: nil),
                    accountJSON("c", name: "Later", state: "a_state_from_a_newer_engine")
                ])]))]
            }
            let accounts = try await client.accounts()
            #expect(accounts.map(\.id) == [accountID, "b", "c"])
            #expect(accounts.first?.address == "work@example.org")
            #expect(accounts.first?.color == 6)
            #expect(accounts.first?.sync == AccountSync(state: .synced, pending: 2))
            #expect(accounts[1].sync.state == nil)
            #expect(accounts[2].sync.state == nil)
        }

        try await step("the accounts being removed come apart, their counts kept in bounds; an older daemon's list says no attention") {
            await engine.setScript { _, _ in
                [ScriptedEngine.result(.object([
                    "accounts": .array([accountJSON(accountID, name: "Work", state: "synced")]),
                    "leaving": .array([
                        .object(["id": .string("b"), "address": .string("b@example.org"), "deleted": .number(5), "total": .number(9)]),
                        .object(["id": .string("c"), "deleted": .number(-3), "total": .number(-1)]),
                        .object(["id": .string("d"), "deleted": .number(12), "total": .number(4)])
                    ])
                ]))]
            }
            let list = try await client.accountList()
            #expect(list.accounts.map(\.id) == [accountID])
            #expect(list.accounts.first?.attention == nil)
            #expect(list.leaving.map(\.id) == ["b", "c", "d"])
            #expect(list.leaving.map(\.progress) == [
                RemoveProgress(deleted: 5, total: 9), RemoveProgress(deleted: 0, total: 0), RemoveProgress(deleted: 4, total: 4)
            ])
        }

        try await step("each account carries what needs the owner's attention, each failure by its class") {
            await engine.setScript { _, _ in
                var work = accountJSON(accountID, name: "Work", state: "error").objectMembers
                work["attention"] = .array([
                    .object(["id": .string("send.failed"), "code": .string("smtp.rejected.554"), "class": .string("refused")]),
                    .object(["id": .string("mail.failed"), "code": .string("imap.net"), "class": .string("sign_in")]),
                    .object(["id": .string("mail.failed"), "code": .string("imap.net"), "retryable": .bool(true)]),
                    .object(["id": .string("send.failed"), "code": .string("smtp.rejected.554")]),
                    .object(["id": .string("mail.failed"), "code": .string("imap.net"), "class": .string("a_class_to_come")]),
                    .object(["id": .string("smime.expiring"), "at": .string("2027-01-02T03:04:05Z")])
                ])
                var home = accountJSON("b", name: "Home", state: "synced").objectMembers
                home["attention"] = .array([])
                return [ScriptedEngine.result(.object(["accounts": .array([.object(work), .object(home)])]))]
            }
            let accounts = try await client.accounts()
            #expect(accounts.first?.attention == [
                EngineAttention(id: "send.failed", code: "smtp.rejected.554", failure: .refused),
                EngineAttention(id: "mail.failed", code: "imap.net", failure: .signIn),
                EngineAttention(id: "mail.failed", code: "imap.net", failure: .passing),
                EngineAttention(id: "send.failed", code: "smtp.rejected.554", failure: .refused),
                EngineAttention(id: "mail.failed", code: "imap.net", failure: .owner),
                EngineAttention(id: "smime.expiring", moment: Date(timeIntervalSince1970: 1_798_859_045))
            ])
            #expect(accounts.last?.attention == [])
        }

        try await step("get reads an account's servers, sign-in, via-fields and off flags, and whether it may choose the server's page") {
            guard case .object(var offered) = detailsJSON else { return }
            offered["server_sign_in"] = .bool(true)
            let answers = [JSONValue.object(offered), detailsJSON]
            let index = Mutex(0)
            await engine.setScript { request, _ in
                guard request.command == "accounts.get" else { return [ScriptedEngine.error("unknown_command")] }
                let answer = index.withLock { position in
                    defer { position += 1 }
                    return answers[min(position, answers.count - 1)]
                }
                return [ScriptedEngine.result(.object(["account": answer]))]
            }
            let before = await engine.commands.count
            let offeredDetails = try await client.accountDetails(accountID)
            #expect(offeredDetails.serverSignIn)
            let details = try await client.accountDetails(accountID)
            #expect(!details.serverSignIn)
            #expect(details == EngineAccountDetails(
                id: accountID, name: "Work", senderName: "Jo Smith", initials: "JS", address: "jo@example.org",
                provider: "standard", color: 3, user: "jo",
                auth: "password", imap: EngineServer(host: "imap.example.org", port: 993, security: "tls"),
                smtp: EngineServer(host: "smtp.example.org", port: 587, security: "starttls"),
                calendars: DAVSide(address: "https://dav.example.org/cal/", waiting: nil, isOff: false, via: "calDAV"),
                contacts: DAVSide(address: nil, waiting: "https://elsewhere.example.net/card/", isOff: true, via: "cardDAV"),
                mailVia: "jmap"))
            #expect(await sent(since: before).first == CommandRequest(command: "accounts.get", params: ["id": accountID]))
        }

        try await step("discover reads the servers found, and a refused password is the engine's code") {
            await engine.setScript { request, _ in
                if request.command == "accounts.discover" {
                    return [ScriptedEngine.result(.object([
                        "imap": server("imap.example.org", 993, "tls"), "smtp": server("smtp.example.org", 465, "tls"),
                        "guessed": .bool(true)
                    ]))]
                }
                return [ScriptedEngine.error("sign_in_needed", "the imap server did not take it")]
            }
            let before = await engine.commands.count
            let found = try await client.discoverServers(email: "jo@example.org")
            #expect(found == EngineDiscovery(
                imap: EngineServer(host: "imap.example.org", port: 993, security: "tls"),
                smtp: EngineServer(host: "smtp.example.org", port: 465, security: "tls"), isGuessed: true))
            #expect(await sent(since: before) == [CommandRequest(command: "accounts.discover", params: ["email": "jo@example.org"])])
            await #expect(throws: ClientError.engine(code: "sign_in_needed", message: "the imap server did not take it", payload: nil)) {
                try await client.changePassword(accountID, password: "wrong")
            }
        }

        try await step("an add outside the domain asks the owner, then adds with the choice; JMAP off says so") {
            await engine.setScript { request, chosen in
                guard request.command == "accounts.add" else { return [ScriptedEngine.error("unknown_command")] }
                if request.params["email"] == "jo@example.org", !chosen {
                    return [ScriptedEngine.error("owner_choice", "Send its password there?", payload: .object([
                        "email": .string("jo@example.org"), "hosts": .array([.string("mail.example.net")])
                    ]))]
                }
                return [ScriptedEngine.result(.object(["account": rowJSON]))]
            }
            let before = await engine.commands.count
            let addition = AccountAddition(
                email: "jo@example.org", password: "secret", senderName: "Jo",
                imap: EngineServer(host: "mail.example.net", port: 993, security: "tls"),
                smtp: EngineServer(host: "::1", port: 465, security: "plain-loopback"),
                calDAV: "https://dav.example.org/cal/")
            do throws(ClientError) {
                _ = try await client.addAccount(addition)
                Issue.record("added without the owner's choice")
            } catch {
                #expect(AccountAddConsent(error)?.hosts == ["mail.example.net"])
            }
            try #expect(await client.addAccount(addition, chosen: true).id == accountID)
            let request = CommandRequest(command: "accounts.add", params: [
                "email": "jo@example.org", "password": "secret", "sender_name": "Jo", "imap": "mail.example.net:993/tls",
                "smtp": "[::1]:465/plain-loopback", "caldav": "https://dav.example.org/cal/"
            ])
            #expect(await sent(since: before) == [request, request])
            #expect(AccountAddConsent(.malformed) == nil)

            var noJMAP = AccountAddition(email: "bo@example.org", password: "secret")
            noJMAP.useJMAP = false
            _ = try await client.addAccount(noJMAP)
            #expect(await sent(since: before).last == CommandRequest(command: "accounts.add", params: [
                "email": "bo@example.org", "password": "secret", "use_jmap": "no"
            ]))

            await engine.setScript { request, _ in
                switch request.command {
                case "accounts.provider":
                    return [ScriptedEngine.result(.object(["provider": .string("microsoft"), "oauth": .bool(true)]))]
                case "accounts.signin":
                    return [ScriptedEngine.progress("The browser is open at login.example.net: sign in there."),
                            ScriptedEngine.result(.object(["account": rowJSON]))]
                default: return [ScriptedEngine.error("unknown_command")]
                }
            }
            let provider = try await client.accountProvider(email: "jo@example.org")
            #expect(provider == AccountProviderInfo(provider: "microsoft", isOAuth: true))
            let notes = Notes()
            let signed = try await client.signIn(email: "jo@example.org", provider: "microsoft") { notes.add($0) }
            #expect(signed.id == accountID)
            #expect(notes.all.count == 1)
            _ = try await client.signIn(email: "jo@example.org")
            #expect(await sent(since: before).suffix(3) == [
                CommandRequest(command: "accounts.provider", params: ["email": "jo@example.org"]),
                CommandRequest(command: "accounts.signin", params: ["email": "jo@example.org", "provider": "microsoft"]),
                CommandRequest(command: "accounts.signin", params: ["email": "jo@example.org"])
            ])
        }

        try await step("the changes name what they change, and blanking an address that loses unsent changes is the owner's choice") {
            await engine.setScript { request, _ in
                switch request.command {
                case "accounts.set", "accounts.dav_confirm": return [ScriptedEngine.result(.object(["account": detailsJSON]))]
                default: return [ScriptedEngine.error("unknown_command")]
                }
            }
            let before = await engine.commands.count
            try await client.updateAccount(accountID, name: "Home")
            try await client.updateAccount(accountID, senderName: "Jo Smith", initials: "")
            try await client.changePassword(accountID, password: "new password")
            let set = try await client.setDAVAddresses(account: accountID, calDAV: "https://dav.example.org/cal/", cardDAV: nil)
            #expect(set.calendars.address == "https://dav.example.org/cal/")
            try await client.setDAVAddresses(account: accountID, calDAV: "", cardDAV: "")
            _ = try await client.answerDAVAddress(account: accountID, kind: .contacts, yes: false)
            _ = try await client.answerDAVAddress(account: accountID, kind: .calendars, yes: true)
            #expect(await sent(since: before) == [
                CommandRequest(command: "accounts.set", params: ["account": accountID, "name": "Home"]),
                CommandRequest(command: "accounts.set", params: ["account": accountID, "sender_name": "Jo Smith", "initials": ""]),
                CommandRequest(command: "accounts.set", params: ["account": accountID, "password": "new password"]),
                CommandRequest(command: "accounts.set", params: ["account": accountID, "caldav": "https://dav.example.org/cal/"]),
                CommandRequest(command: "accounts.set", params: ["account": accountID, "caldav": "", "carddav": ""]),
                CommandRequest(command: "accounts.dav_confirm", params: ["account": accountID, "kind": "contacts", "yes": "no"]),
                CommandRequest(command: "accounts.dav_confirm", params: ["account": accountID, "kind": "calendars", "yes": "yes"])
            ])

            let choice = ClientError.engine(
                code: "owner_choice", message: "Change the account?",
                payload: .object(["unsent_calendars": .number(2), "unsent_contacts": .number(-1)]))
            #expect(DAVLoss(choice) == DAVLoss(events: 2, contacts: 0))
            #expect(DAVLoss(.engine(code: "invalid_input", message: "", payload: nil)) == nil)
        }

        try await step("the addresses commands name what they change, the list and compose name the sender") {
            await engine.setScript { request, _ in
                switch request.command {
                case "accounts.addresses", "accounts.addresses.add", "accounts.addresses.update", "accounts.addresses.remove":
                    return [ScriptedEngine.result(addressesJSON)]
                case "accounts.addresses.suggest":
                    return [ScriptedEngine.result(.object(["addresses": .array([.object([
                        "address": .string("sales@example.org"), "name": .string("Sales")])]), "fromServer": .bool(true)]))]
                case "accounts.list":
                    return [ScriptedEngine.result(.object(["accounts": .array([.object([
                        "id": .string(accountID), "name": .string("Jo"), "address": .string("jo@example.org"),
                        "provider": .string("standard"), "sync": .object(["pending": .number(0)]),
                        "senders": .array([.object(["address": .string("info@example.org"), "name": .string("Info")])])
                    ])])]))]
                case "mail.compose":
                    return [ScriptedEngine.result(.object(["account": .string(accountID),
                        "from": .object(["name": .string("Info"), "email": .string("info@example.org")])]))]
                case "mail.write":
                    return [ScriptedEngine.result(.object(["draft": .string("m1"), "sent": .bool(false)]))]
                default: return [ScriptedEngine.error("unknown_command")]
                }
            }
            let before = await engine.commands.count
            let info = EngineSenderAddress(address: "info@example.org", name: "Info", signature: "-- Info", ownSignature: true)
            try #expect(await client.senderAddresses(accountID) == [info])
            let suggested = try await client.suggestedAddresses(accountID)
            #expect(suggested.fromServer && suggested.addresses == [EngineSenderAddress(address: "sales@example.org", name: "Sales")])
            _ = try await client.addSenderAddress(accountID, address: "sales@example.org", name: "Sales", fromServer: true)
            _ = try await client.updateSenderAddress(accountID, info)
            _ = try await client.removeSenderAddress(accountID, address: "info@example.org")
            #expect(await sent(since: before) == [
                CommandRequest(command: "accounts.addresses", params: ["id": accountID]),
                CommandRequest(command: "accounts.addresses.suggest", params: ["id": accountID]),
                CommandRequest(command: "accounts.addresses.add", params: [
                    "id": accountID, "address": "sales@example.org", "name": "Sales", "from_server": "yes"]),
                CommandRequest(command: "accounts.addresses.update", params: [
                    "id": accountID, "address": "info@example.org", "name": "Info", "signature": "-- Info", "own_signature": "yes"]),
                CommandRequest(command: "accounts.addresses.remove", params: ["id": accountID, "address": "info@example.org"])
            ])

            try #expect(await client.accounts().first?.senders == [EngineSender(address: "info@example.org", name: "Info")])
            let start = try await client.compose(.new, account: accountID, from: "info@example.org")
            #expect(start.from == MailAddress(name: "Info", email: "info@example.org"))
            _ = try await client.write(WriteRequest(kind: .new, account: accountID, from: "info@example.org"))
            let commands = await sent(since: before)
            #expect(commands.first { $0.command == "mail.compose" }?.params["from"] == "info@example.org")
            #expect(commands.last?.params["from"] == "info@example.org")
            // A draft from an address no longer the account's names it.
            #expect(NotSentReason(rawValue: "sender_unknown") == .senderUnknown)
        }

        try await step("refresh sends the area and what it names, one that does not wait says so, metered is yes or no") {
            await engine.setScript { request, _ in
                if request.command == "sync.zone_changed" {
                    return [ScriptedEngine.result(.object(["zone": .string(request.params["zone"] ?? "")]))]
                }
                if request.command == "sync.metered" { return [ScriptedEngine.result(.object(["metered": .bool(true)]))] }
                guard request.command == "sync.refresh" else { return [ScriptedEngine.result(.object([:]))] }
                let account = JSONValue.object(["id": .string(accountID), "state": .string("offline"), "pending": .number(1)])
                return [ScriptedEngine.result(.object(["accounts": .array([account])]))]
            }
            let before = await engine.commands.count
            let standing = try await client.refresh(area: .shown, account: accountID, folder: "f7")
            #expect(standing == [AccountStanding(id: accountID, sync: AccountSync(state: .offline, pending: 1))])
            _ = try await client.refresh()
            _ = try await client.refresh(wait: false)
            try await client.networkChanged()
            try await client.dayChanged()
            try #expect(await client.zoneChanged("Europe/Stockholm") == "Europe/Stockholm")
            try await client.connectionMetered(true)
            try await client.connectionMetered(false)
            try await client.remindersAgain()
            #expect(await sent(since: before) == [
                CommandRequest(command: "sync.refresh", params: ["area": "shown", "account": accountID, "folder": "f7"]),
                CommandRequest(command: "sync.refresh", params: ["area": "all"]),
                // The catalog is read once, to know whether the daemon takes `wait`.
                CommandRequest(command: "commands"),
                CommandRequest(command: "sync.refresh", params: ["area": "all", "wait": "no"]),
                CommandRequest(command: "sync.network_changed"),
                CommandRequest(command: "sync.day_changed"),
                CommandRequest(command: "sync.zone_changed", params: ["zone": "Europe/Stockholm"]),
                CommandRequest(command: "sync.metered", params: ["metered": "yes"]),
                CommandRequest(command: "sync.metered", params: ["metered": "no"]),
                CommandRequest(command: "sync.reminders_again")
            ])
            await engine.setScript { _, _ in [ScriptedEngine.result(.object(["accounts": .string("many")]))] }
            await #expect(throws: ClientError.malformed) { _ = try await client.refresh() }
        }

        try await step("an older daemon is asked to refresh without wait, its catalog read once per connection") {
            let older = ScriptedEngine { request, _ in
                switch request.command {
                case "commands":
                    let refresh = JSONValue.object([
                        "name": .string("sync.refresh"),
                        "params": .array([.object(["name": .string("area"), "kind": .string("string")])])
                    ])
                    return [ScriptedEngine.result(.object(["commands": .array([refresh])]))]
                case "sync.refresh" where request.params["wait"] != nil:
                    return [ScriptedEngine.error("resolve_failed", "sync.refresh takes no wait")]
                default:
                    return [ScriptedEngine.result(.object(["accounts": .array([])]))]
                }
            }
            let old = try await started(older, contract: false)
            _ = try await old.refresh(wait: false)
            _ = try await old.refresh(wait: false)
            let refreshes = await older.commands.filter { $0.command == "sync.refresh" }
            #expect(refreshes.map(\.params) == [["area": "all"], ["area": "all"]])
            #expect(await older.commands.filter { $0.command == "commands" }.count == 1)
        }

        try await step("remove names the account and reports how far it got, reset hears progress, a gone account is the engine's error") {
            await engine.setSessionScript { request, _, session in
                for deleted in [0, 400, 1000] {
                    let step: JSONValue = .object(["deleted": .number(Double(deleted)), "total": .number(1000)])
                    await engine.emit(ScriptedEngine.progress("Deleted", payload: step), session: session)
                }
                return [ScriptedEngine.result(.object(["id": .string(request.params["id"] ?? "")]))]
            }
            let before = await engine.commands.count
            let removing = Seen()
            try await client.removeAccount(accountID) { removing.add($0) }
            #expect(removing.all == [
                RemoveProgress(deleted: 0, total: 1000), RemoveProgress(deleted: 400, total: 1000),
                RemoveProgress(deleted: 1000, total: 1000)
            ])
            let resetting = Seen()
            try await client.resetAccount(accountID) { resetting.add($0) }
            #expect(resetting.all.count == 3)
            #expect(await sent(since: before) == [
                CommandRequest(command: "accounts.remove", params: ["id": accountID]),
                CommandRequest(command: "accounts.reset", params: ["id": accountID])
            ])
            await engine.setScript { _, _ in [ScriptedEngine.error("not_found", "no account")] }
            await #expect(throws: ClientError.engine(code: "not_found", message: "no account", payload: nil)) {
                try await client.removeAccount(accountID)
            }
        }

        try await step("notifications allowed is what the daemon says") {
            for allowed in [true, false] {
                await engine.setScript { _, _ in [ScriptedEngine.result(.object(["allowed": .bool(allowed)]))] }
                let before = await engine.commands.count
                try #expect(await client.notificationsAllowed() == allowed)
                #expect(await sent(since: before) == [CommandRequest(command: "notifications.status")])
            }
        }
    }

    @Test(.scenario) func theBuildsValuesGoToTheEngine() async throws {
        try await step("the build's values go under the engine's keys, and an unset Info.plist value is none") {
            let info = [
                "OutwrightMicrosoft": "YES", "OutwrightMicrosoftClientID": "client",
                "OutwrightMicrosoftRedirect": "msauth://x",
                "OutwrightOpenPGP": "YES", "OutwrightSMIME": "NO", "OutwrightPlus": "YES",
                "OutwrightPlusFeatures": "smime,vault",
                "OutwrightRelay": "https://relay.example.org/v1", "OutwrightAPNsEnvironment": "development",
                "OutwrightAppGroup": "group.org.example", "OutwrightPlan": "full", "OutwrightUsageSite": "not the engine's",
                "OutwrightOAuthClientDocument": "https://example.org/oauth/client"
            ]
            let read = try JSONDecoder().decode([String: String].self, from: EngineBuild.values { info[$0] })
            #expect(read == [
                "microsoft": "YES", "microsoft_client_id": "client", "microsoft_redirect": "msauth://x", "openpgp": "YES",
                "smime": "NO", "plus": "YES", "plus_features": "smime,vault", "relay": "https://relay.example.org/v1", "apns_environment": "development",
                "app_group": "group.org.example", "plan": "full",
                "oauth_client_document": "https://example.org/oauth/client"
            ])
            // Read straight from an Info.plist: a value left unset, which reaches it as nothing or as
            // its own `$(NAME)`, is no value.
            let plist: [String: Any] = [
                "OutwrightRelay": " https://relay.example.org/v1 ", "OutwrightAppGroup": "$(OUTWRIGHT_APP_GROUP)",
                "OutwrightPlus": "", "OutwrightOpenPGP": 1
            ]
            let unset = try JSONDecoder().decode([String: String].self, from: EngineBuild.values(info: plist))
            #expect(unset == ["relay": "https://relay.example.org/v1"])
            #expect(EngineBuild.value("OutwrightAppGroup", info: plist) == nil)
            #expect(EngineBuild.value("OutwrightAppGroup", info: ["OutwrightAppGroup": "group.org.example"]) == "group.org.example")
        }

        try await step("the app and the engine show one version, and the open build gives none") {
            let info: [String: Any] = ["OutwrightVersion": "0.2.3-abc1234", "CFBundleShortVersionString": "0.2"]
            #expect(EngineBuild.version(info: info) == "0.2.3-abc1234")
            let read = try JSONDecoder().decode([String: String].self, from: EngineBuild.values(info: info))
            #expect(read["version"] == "0.2.3-abc1234")

            let bare: [String: Any] = ["OutwrightVersion": "$(OUTWRIGHT_VERSION)", "CFBundleShortVersionString": "0.2"]
            #expect(EngineBuild.version(info: bare) == "0.2")
            let readBare = try JSONDecoder().decode([String: String].self, from: EngineBuild.values(info: bare))
            #expect(readBare["version"] == "0.2")

            let open = try JSONDecoder().decode([String: String].self, from: EngineBuild.values { _ in nil })
            #expect(open.isEmpty)
        }
    }
}
