// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

private func started(_ engine: ScriptedEngine) async throws -> EngineClient {
    let client = EngineClient(connection: engine, name: "test", version: "1")
    _ = try await client.start()
    return client
}

private let accountID = "6f1c2e4a-8b3d-4c5e-9f20-1a2b3c4d5e6f"

private func server(_ host: String, _ port: Double, _ security: String) -> JSONValue {
    .object(["host": .string(host), "port": .number(port), "security": .string(security)])
}

private let detailsJSON = JSONValue.object([
    "id": .string(accountID), "name": .string("Work"), "sender_name": .string("Jo Smith"), "initials": .string("JS"),
    "address": .string("jo@example.org"), "provider": .string("standard"), "color": .number(3), "user": .string("jo"), "auth": .string("password"),
    "imap": server("imap.example.org", 993, "tls"), "smtp": server("smtp.example.org", 587, "starttls"),
    "caldav": .string("https://dav.example.org/cal/"), "caldav_waiting": .string(""), "caldav_off": .bool(false),
    "carddav": .string(""), "carddav_waiting": .string("https://elsewhere.example.net/card/"), "carddav_off": .bool(true),
    "mail_via": .string("jmap"), "calendars_via": .string("calDAV"), "contacts_via": .string("cardDAV")
])

private let rowJSON = JSONValue.object([
    "id": .string(accountID), "name": .string("Home"), "sender_name": .string("Jo Smith"), "initials": .string("H"),
    "address": .string("jo@example.org"), "provider": .string("standard"), "color": .number(2)
])

@Suite struct AccountSettingsTests {
    @Test func theListGivesEachAccountsColour() async throws {
        let engine = ScriptedEngine { _, _ in
            [ScriptedEngine.result(.object(["accounts": .array([.object([
                "id": .string(accountID), "name": .string("Work"), "address": .string("jo@example.org"),
                "provider": .string("standard"), "color": .number(6), "sync": .object(["pending": .number(0)])
            ])])]))]
        }
        #expect(try await started(engine).accounts().first?.color == 6)
    }

    @Test func getReadsTheAccountsSettings() async throws {
        let engine = ScriptedEngine { request, _ in
            request.command == "accounts.get"
                ? [ScriptedEngine.result(.object(["account": detailsJSON]))] : [ScriptedEngine.error("unknown_command")]
        }
        let details = try await started(engine).accountDetails(accountID)
        #expect(details == EngineAccountDetails(
            id: accountID, name: "Work", senderName: "Jo Smith", initials: "JS", address: "jo@example.org",
            provider: "standard", color: 3, user: "jo",
            auth: "password", imap: EngineServer(host: "imap.example.org", port: 993, security: "tls"),
            smtp: EngineServer(host: "smtp.example.org", port: 587, security: "starttls"),
            calendars: DAVSide(address: "https://dav.example.org/cal/", waiting: nil, isOff: false, via: "calDAV"),
            contacts: DAVSide(address: nil, waiting: "https://elsewhere.example.net/card/", isOff: true, via: "cardDAV"),
            mailVia: "jmap"))
        #expect(await engine.commands == [CommandRequest(command: "accounts.get", params: ["id": accountID])])
    }

    /// Blanking an address that loses unsent changes is the owner's choice: the engine's report
    /// says how many of each.
    @Test func theLossOfABlankedAddressIsReadFromTheOwnersChoice() {
        let choice = ClientError.engine(
            code: "owner_choice", message: "Change the account?",
            payload: .object(["unsent_calendars": .number(2), "unsent_contacts": .number(-1)]))
        #expect(DAVLoss(choice) == DAVLoss(events: 2, contacts: 0))
        #expect(DAVLoss(.engine(code: "invalid_input", message: "", payload: nil)) == nil)
    }

    @Test func theAccountsChangesNameWhatTheyChange() async throws {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "accounts.set", "accounts.dav_confirm": return [ScriptedEngine.result(.object(["account": detailsJSON]))]
            default: return [ScriptedEngine.error("unknown_command")]
            }
        }
        let client = try await started(engine)
        try await client.updateAccount(accountID, name: "Home")
        try await client.updateAccount(accountID, senderName: "Jo Smith", initials: "")
        try await client.changePassword(accountID, password: "new password")
        let set = try await client.setDAVAddresses(account: accountID, calDAV: "https://dav.example.org/cal/", cardDAV: nil)
        #expect(set.calendars.address == "https://dav.example.org/cal/")
        try await client.setDAVAddresses(account: accountID, calDAV: "", cardDAV: "")
        _ = try await client.answerDAVAddress(account: accountID, kind: .contacts, yes: false)
        _ = try await client.answerDAVAddress(account: accountID, kind: .calendars, yes: true)
        #expect(await engine.commands == [
            CommandRequest(command: "accounts.set", params: ["account": accountID, "name": "Home"]),
            CommandRequest(command: "accounts.set", params: ["account": accountID, "sender_name": "Jo Smith", "initials": ""]),
            CommandRequest(command: "accounts.set", params: ["account": accountID, "password": "new password"]),
            CommandRequest(command: "accounts.set", params: ["account": accountID, "caldav": "https://dav.example.org/cal/"]),
            CommandRequest(command: "accounts.set", params: ["account": accountID, "caldav": "", "carddav": ""]),
            CommandRequest(command: "accounts.dav_confirm", params: ["account": accountID, "kind": "contacts", "yes": "no"]),
            CommandRequest(command: "accounts.dav_confirm", params: ["account": accountID, "kind": "calendars", "yes": "yes"])
        ])
    }

    @Test func aRefusedPasswordIsTheEnginesCode() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.error("sign_in_needed", "the imap server did not take it")] }
        let client = try await started(engine)
        await #expect(throws: ClientError.engine(code: "sign_in_needed", message: "the imap server did not take it", payload: nil)) {
            try await client.changePassword(accountID, password: "wrong")
        }
    }

    @Test func discoverReadsTheServersFound() async throws {
        let engine = ScriptedEngine { _, _ in
            [ScriptedEngine.result(.object([
                "imap": server("imap.example.org", 993, "tls"), "smtp": server("smtp.example.org", 465, "tls"),
                "guessed": .bool(true)
            ]))]
        }
        let found = try await started(engine).discoverServers(email: "jo@example.org")
        #expect(found == EngineDiscovery(
            imap: EngineServer(host: "imap.example.org", port: 993, security: "tls"),
            smtp: EngineServer(host: "smtp.example.org", port: 465, security: "tls"), isGuessed: true))
        #expect(await engine.commands == [CommandRequest(command: "accounts.discover", params: ["email": "jo@example.org"])])
    }

    @Test func anAddOutsideTheDomainIsTheOwnersChoiceThenAddedWithIt() async throws {
        let engine = ScriptedEngine { request, chosen in
            guard request.command == "accounts.add" else { return [ScriptedEngine.error("unknown_command")] }
            guard chosen else {
                return [ScriptedEngine.error("owner_choice", "Send its password there?", payload: .object([
                    "email": .string("jo@example.org"), "hosts": .array([.string("mail.example.net")])
                ]))]
            }
            return [ScriptedEngine.result(.object(["account": rowJSON]))]
        }
        let client = try await started(engine)
        let addition = AccountAddition(
            email: "jo@example.org", password: "secret", senderName: "Jo",
            imap: EngineServer(host: "mail.example.net", port: 993, security: "tls"),
            smtp: EngineServer(host: "::1", port: 465, security: "plain-loopback"),
            calDAV: "https://dav.example.org/cal/")
        do {
            _ = try await client.addAccount(addition)
            Issue.record("added without the owner's choice")
        } catch {
            #expect(AccountAddConsent(error)?.hosts == ["mail.example.net"])
        }
        let added = try await client.addAccount(addition, chosen: true)
        #expect(added.id == accountID)
        let sent = CommandRequest(command: "accounts.add", params: [
            "email": "jo@example.org", "password": "secret", "sender_name": "Jo", "imap": "mail.example.net:993/tls",
            "smtp": "[::1]:465/plain-loopback", "caldav": "https://dav.example.org/cal/"
        ])
        #expect(await engine.commands == [sent, sent])
        #expect(AccountAddConsent(.malformed) == nil)
    }

    @Test func anAccountAddedWithUseJMAPOffSaysSoInTheAdd() async throws {
        let engine = ScriptedEngine { request, _ in
            guard request.command == "accounts.add" else { return [ScriptedEngine.error("unknown_command")] }
            return [ScriptedEngine.result(.object(["account": rowJSON]))]
        }
        let client = try await started(engine)
        var addition = AccountAddition(email: "jo@example.org", password: "secret")
        addition.useJMAP = false
        _ = try await client.addAccount(addition)
        #expect(await engine.commands == [CommandRequest(command: "accounts.add", params: [
            "email": "jo@example.org", "password": "secret", "use_jmap": "no"
        ])])
    }

    @Test func signInAndProviderNameTheAddress() async throws {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "accounts.provider":
                return [ScriptedEngine.result(.object(["provider": .string("microsoft"), "oauth": .bool(true)]))]
            case "accounts.signin":
                return [ScriptedEngine.progress("The browser is open at login.example.net: sign in there."),
                        ScriptedEngine.result(.object(["account": rowJSON]))]
            default: return [ScriptedEngine.error("unknown_command")]
            }
        }
        let client = try await started(engine)
        #expect(try await client.accountProvider(email: "jo@example.org") == AccountProviderInfo(provider: "microsoft", isOAuth: true))
        let notes = Notes()
        let signed = try await client.signIn(email: "jo@example.org", provider: "microsoft") { notes.add($0) }
        #expect(signed.id == accountID)
        #expect(notes.all.count == 1)
        _ = try await client.signIn(email: "jo@example.org")
        #expect(await engine.commands == [
            CommandRequest(command: "accounts.provider", params: ["email": "jo@example.org"]),
            CommandRequest(command: "accounts.signin", params: ["email": "jo@example.org", "provider": "microsoft"]),
            CommandRequest(command: "accounts.signin", params: ["email": "jo@example.org"])
        ])
    }

    @Test func remindersAgainIsTheCue() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object([:]))] }
        let client = try await started(engine)
        try await client.remindersAgain()
        #expect(await engine.commands == [CommandRequest(command: "sync.reminders_again")])
    }

    @Test func notificationsAllowedIsWhatTheDaemonSays() async throws {
        for allowed in [true, false] {
            let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["allowed": .bool(allowed)]))] }
            let client = try await started(engine)
            #expect(try await client.notificationsAllowed() == allowed)
            #expect(await engine.commands == [CommandRequest(command: "notifications.status")])
        }
    }
}

/// The progress notes a call saw.
private final class Notes: Sendable {
    private let notes = Mutex<[String]>([])
    func add(_ note: String) { notes.withLock { $0.append(note) } }
    var all: [String] { notes.withLock { $0 } }
}
