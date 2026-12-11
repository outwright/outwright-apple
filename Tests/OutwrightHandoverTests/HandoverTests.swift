// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightHandover
@testable import OutwrightUI

/// An engine host in memory for the app's model.
actor Host: EngineHosting {
    func connection() throws(EngineHostFailure) -> any EngineConnection { throw EngineHostFailure(reason: "none") }
    func suspend(grace: Duration) throws(EngineHostFailure) {}
    func resume() throws(EngineHostFailure) {}
}

/// A command held until the test lets it go: `reached` waits for it to come, `release` lets it answer.
final class HeldCommand: Sendable {
    private let state = Mutex<(came: Bool, released: Bool, comeWaiters: [CheckedContinuation<Void, Never>],
        releaseWaiters: [CheckedContinuation<Void, Never>])>((false, false, [], []))

    /// The command came; waits for its release.
    func hold() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let (waiters, go) = state.withLock { state -> ([CheckedContinuation<Void, Never>], Bool) in
                state.came = true
                let waiters = state.comeWaiters
                state.comeWaiters = []
                if !state.released { state.releaseWaiters.append(done) }
                return (waiters, state.released)
            }
            for waiter in waiters { waiter.resume() }
            if go { done.resume() }
        }
    }

    /// Waits until the command has come.
    func reached() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let came = state.withLock { state -> Bool in
                if !state.came { state.comeWaiters.append(done) }
                return state.came
            }
            if came { done.resume() }
        }
    }

    /// Lets the command answer.
    func release() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.released = true
            let waiters = state.releaseWaiters
            state.releaseWaiters = []
            return waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

/// The engine the handover hands to: it answers every command, keeps what the handover sent, fails
/// the commands named in `failing` while they are there, and answers a command given its own
/// answer (`answer(_:with:)`) with that. Each app made on it (`app(_:parts:)`, a launch) gets a
/// connection of its own, as each launch does; what was sent is read across all of them.
final class HandedEngine: Sendable {
    private let connections = Mutex<[ScriptedEngine]>([])
    private let failing = Mutex<[String: String]>([:])
    private let answers = Mutex<[String: [JSONValue]]>([:])
    private let calendarIDs = Mutex<[String: String]>([:])
    private let held = Mutex<[String: HeldCommand]>([:])

    /// A new connection to the engine, answering as it does.
    private func connect() -> ScriptedEngine {
        let engine = ScriptedEngine { [weak self] request, _ in
            await self?.answer(request) ?? [ScriptedEngine.result()]
        }
        connections.withLock { $0.append(engine) }
        return engine
    }

    /// What the engine answers `request` with.
    private func answer(_ request: CommandRequest) async -> [JSONValue] {
        if let held = held.withLock({ $0[request.command] }) {
            await held.hold()
        }
        if let code = failing.withLock({ $0[request.command] }) {
            return [ScriptedEngine.error(code, "no")]
        }
        if let answer = answers.withLock({ $0[request.command] }) {
            return answer
        }
        switch request.command {
        case "setup.import":
            return [ScriptedEngine.result(.object([
                "added": .array([.object(["kind": .string("account"), "label": .string("pat@example.org")])])
            ]))]
        case "push.import_registry":
            return [ScriptedEngine.result(.object([
                "registrations": .number(1), "issued": .number(0), "skipped": .number(0)
            ]))]
        case "accounts.list":
            return [ScriptedEngine.result(.object(["accounts": .array([])]))]
        case "mail.focus":
            return [ScriptedEngine.result(.object(["moved": .number(0)]))]
        case "mail.favorite":
            return [ScriptedEngine.result(.object([
                "id": .string(request.params["folder"] ?? ""), "favorite": .bool(request.params["on"] == "yes")
            ]))]
        case "calendar.find":
            guard let id = calendarIDs.withLock({ $0[request.params["href"] ?? ""] }) else {
                return [ScriptedEngine.error("not_found")]
            }
            return [ScriptedEngine.result(.object(["calendar": .string(id)]))]
        default:
            return [ScriptedEngine.result()]
        }
    }

    /// The command waits, when it comes, until the returned hold is released.
    func hold(_ command: String) -> HeldCommand {
        let hold = HeldCommand()
        held.withLock { $0[command] = hold }
        return hold
    }

    func fail(_ command: String?, code: String = "server_failed") {
        failing.withLock { $0 = command.map { [$0: code] } ?? [:] }
    }

    /// The calendars the engine has, by the address their server gave them.
    func calendars(_ byHref: [String: String]) {
        calendarIDs.withLock { $0 = byHref }
    }

    /// The command answers with this from now on; nil goes back to the usual answer.
    func answer(_ command: String, with events: [JSONValue]?) {
        answers.withLock { $0[command] = events }
    }

    /// setup.import's report from now on: the account added, and these skipped.
    func report(skipping skipped: [(kind: String, label: String, reason: String)]) {
        answer("setup.import", with: [ScriptedEngine.result(.object([
            "added": .array([.object(["kind": .string("account"), "label": .string("pat@example.org")])]),
            "skipped": .array(skipped.map { skip in
                .object([
                    "item": .object(["kind": .string(skip.kind), "label": .string(skip.label)]),
                    "reason": .string(skip.reason)
                ])
            })
        ]))])
    }

    /// Every command the apps ran, on every connection.
    func sent(_ command: String) async -> [CommandRequest] {
        var sent: [CommandRequest] = []
        for connection in connections.withLock({ $0 }) {
            sent += await connection.commands.filter { $0.command == command }
        }
        return sent
    }

    /// Every settings request the apps sent, on every connection.
    func settingsRequests() async -> [JSONValue] {
        var requests: [JSONValue] = []
        for connection in connections.withLock({ $0 }) {
            requests += await connection.settingsRequests
        }
        return requests
    }

    /// The settings the handover set, by key.
    func settingsSet() async -> [String: JSONValue] {
        var set: [String: JSONValue] = [:]
        for settings in await settingsRequests() {
            guard settings["operation"]?.string == "settings.set", let key = settings["key"]?.string else { continue }
            set[key] = settings["value"] ?? .null
        }
        return set
    }

    @MainActor
    func app(_ phone: OldPhone, parts: [any OldSetupPart] = []) -> AppModel {
        let app = AppModel(client: AppModel.engineClient(connect()), host: Host())
        app.handover.reader = phone.handover(parts: parts)
        app.handover.defaults = phone.defaults
        return app
    }
}

/// A closed part as a build adds one (OpenPGP's keys, S/MIME's certificates).
struct KeysPart: OldSetupPart {
    let name = "openpgp"
    let version = 1
    let title = "OpenPGP keys"
    let keychainPrefix = "openpgp."

    func export(_ context: OldSetupContext) throws(HandoverError) -> Data {
        guard let key = try context.keychain.text(service: OldKeychainServices.engine, account: "openpgp.ABCD") else {
            return Data(#"{"ownKeys":[]}"#.utf8)
        }
        let address = context.accounts.first?.email ?? ""
        return Data(#"{"ownKeys":[{"address":"\#(address)","secretKey":"\#(key)"}]}"#.utf8)
    }

    func files(in applicationSupport: URL) -> [URL] {
        Self.sqliteFiles(applicationSupport.appendingPathComponent("openpgp.sqlite"))
    }
}

@Suite struct HandoverTests {
    /// Every account comes with its password, or its refresh token and the client id it was issued
    /// to; its Notifications switch, its servers and signature as they were; the subscribed
    /// calendars with their addresses; and the parts the build adds (its keys and certificates).
    @Test func testHandoverCarriesAccountsKeysCertificates() async throws {
        let phone = try OldPhone()
        let pat = try phone.account("pat@example.org", signature: "Pat\nexample.org", calDAVOff: true)
        let work = try phone.account(
            "pat@work.example.org", password: nil, auth: "oauth", provider: "microsoft", refreshToken: "refresh-1",
            sortOrder: 1)
        try phone.notices(pat)
        try phone.subscription("Holidays", address: "https://cal.example.org/s3cret/holidays.ics")
        phone.keychain.set(Data("-----BEGIN PGP PRIVATE KEY BLOCK-----".utf8), service: OldKeychainServices.engine,
            account: "openpgp.ABCD")
        let read = try #require(try phone.handover(parts: [KeysPart()], clientIDs: ["microsoft": "client-1"]).readOldSetup())
        #expect(read.accounts == 2)
        let file = try OpenedSetup(read)
        let accounts = file.list("accounts", "accounts")
        #expect(accounts.count == 2)
        let first = try #require(accounts.first)
        let account = try #require(first["account"] as? [String: Any])
        #expect((account["id"] as? [String: Any])?["raw"] as? String == pat.uuidString)
        #expect(account["email"] as? String == "pat@example.org")
        #expect(account["signature"] as? String == "Pat\nexample.org")
        #expect(account["calDAVOff"] as? Bool == true)
        #expect((account["imap"] as? [String: Any])?["host"] as? String == "imap.example.org")
        #expect(first["password"] as? String == "hunter2")
        #expect(first["notifies"] as? Bool == true)
        let second = try #require(accounts.last)
        #expect(((second["account"] as? [String: Any])?["id"] as? [String: Any])?["raw"] as? String == work.uuidString)
        #expect(second["refreshToken"] as? String == "refresh-1")
        #expect(second["clientID"] as? String == "client-1")
        #expect(second["password"] == nil)
        #expect(second["notifies"] as? Bool == false)
        let calendars = file.list("subscriptions", "calendars")
        #expect(calendars.first?["address"] as? String == "https://cal.example.org/s3cret/holidays.ics")
        #expect(calendars.first?["name"] as? String == "Holidays")
        #expect(file.list("openpgp", "ownKeys").first?["address"] as? String == "pat@example.org")
    }

    /// The handover reads the old app's items under the services the build names for them.
    @Test func testAHandoverReadsTheKeychainUnderTheBuildsNames() throws {
        let phone = try OldPhone()
        let names = OldKeychainNames(engine: "org.example.old", push: "org.example.old.push")
        let pat = try phone.account("pat@example.org", password: nil)
        phone.keychain.set(Data("hunter2".utf8), service: "org.example.old", account: pat.uuidString)
        let read = try #require(try phone.handover(names: names).readOldSetup())
        #expect(try OpenedSetup(read).list("accounts", "accounts").first?["password"] as? String == "hunter2")
    }

    /// A build that names no old services (the open build) reads none of the keychain's items and
    /// removes none: the accounts still come, without their secrets.
    @Test func testABuildThatNamesNoOldKeychainLeavesItAlone() throws {
        let phone = try OldPhone()
        try phone.account("pat@example.org")
        phone.keychain.set(Data("device".utf8), service: OldKeychainServices.push, account: "device")
        let handover = phone.handover(names: .none)
        let read = try #require(try handover.readOldSetup())
        let accounts = try OpenedSetup(read).list("accounts", "accounts")
        #expect(accounts.count == 1)
        #expect(accounts.first?["password"] == nil)
        try handover.removeOldSetup()
        #expect(phone.keychain.keys.count == 2)
    }

    /// #175: an account the old store kept without a provider is handed over as a standard one, and
    /// one kept as `own-server` as it was (the engine reads it as standard: TestThePhonesAccountsPartIsRead).
    @Test func testAnAccountWithoutAProviderIsHandedOverAsStandard() throws {
        let phone = try OldPhone()
        try phone.account("pat@example.org", provider: "")
        try phone.account("bo@example.org", provider: "own-server", sortOrder: 1)
        let read = try #require(try phone.handover().readOldSetup())
        let providers = try OpenedSetup(read).list("accounts", "accounts").map {
            ($0["account"] as? [String: Any])?["provider"] as? String
        }
        #expect(providers == ["standard", "own-server"])
    }

    /// The settings the engine acts on that the app kept in its defaults come along (Focused, the
    /// default account by the engine's id), and the handover sets each on the engine.
    @Test @MainActor func testHandoverCarriesSettings() async throws {
        let phone = try OldPhone()
        let pat = try phone.account("pat@example.org")
        phone.defaults.set(false, forKey: "focusedInbox")
        phone.defaults.set(pat.uuidString, forKey: "defaultAccount")
        phone.defaults.set([Int64(3)], forKey: SettingsKeys.shownCalendars)
        let read = try #require(try phone.handover().readOldSetup())
        #expect(read.settings == ["focused": .bool(false), "default_account": .text(pat.uuidString.lowercased())])
        let engine = HandedEngine()
        let app = engine.app(phone)
        await app.startEngine()
        let set = await engine.settingsSet()
        #expect(set["focused"] == .bool(false))
        #expect(set["default_account"] == .string(pat.uuidString.lowercased()))
        // What the phone kept by the Swift store's numbers names nothing on the engine.
        #expect(phone.defaults.object(forKey: SettingsKeys.shownCalendars) == nil)
    }

    /// The push registry comes as `push.import_registry` takes it: the device with its secret and
    /// token, each registration with its keys, the addresses issued and dropped.
    @Test @MainActor func testHandoverCarriesPushRegistry() async throws {
        let phone = try OldPhone()
        let pat = try phone.account("pat@example.org")
        try phone.push(pat, email: "pat@example.org")
        phone.issuedAddress(pat)
        let read = try #require(try phone.handover().readOldSetup())
        // Push on counts as the account's Notifications switch.
        #expect(try OpenedSetup(read).list("accounts", "accounts").first?["notifies"] as? Bool == true)
        let push = try #require(read.push)
        let registry = try #require(try JSONSerialization.jsonObject(with: push) as? [String: Any])
        let device = try #require(registry["device"] as? [String: Any])
        #expect(device["id"] as? String == "device-1")
        #expect(device["secret"] as? String == "device-secret")
        #expect(device["token"] as? String == Data([0xAB, 0xCD, 0x01]).base64EncodedString())
        let registration = try #require((registry["registrations"] as? [[String: Any]])?.first)
        #expect(registration["account"] as? String == pat.uuidString)
        #expect(registration["subscription"] as? String == "sub-1")
        #expect(registration["push_url"] as? String == "https://push.example.org/v1/push/sub-1")
        #expect(registration["method"] as? String == "jmap")
        #expect(registration["handle"] as? String == "jmap-sub-1")
        #expect(registration["keys"] as? String == OldPhone.keys.base64EncodedString())
        let issued = try #require((registry["issued"] as? [[String: Any]])?.first)
        #expect(issued["handle"] as? String == "channel-2")
        #expect(issued["address"] as? String == "https://push.example.org/v1/channels/channel-2")
        #expect(registry["dropped"] as? [String] == [pat.uuidString])

        let engine = HandedEngine()
        let app = engine.app(phone)
        await app.startEngine()
        let sent = await engine.sent("push.import_registry")
        #expect(sent.count == 1)
        #expect(sent.first?.params["data"].flatMap { Data(base64Encoded: $0) } == push)
        // Done: the push files and items go, but the App Attest key the relay knows the device by.
        #expect(!FileManager.default.fileExists(atPath: phone.container.appendingPathComponent("push-registry.json").path))
        #expect(phone.keychain.keys.map(\.account) == [OldKeychainServices.attestKey])
    }

    /// A message waiting in the outbox is dropped as decided: nothing of it is in the file, nothing
    /// is asked, the screen says what happens, and the store goes with it.
    @Test @MainActor func testHandoverDropsOutboxQuietly() async throws {
        let phone = try OldPhone()
        let pat = try phone.account("pat@example.org")
        try phone.outbox(pat, subject: "Unsent quarterly figures")
        let engine = HandedEngine()
        let app = engine.app(phone)
        await app.startEngine()
        let imports = await engine.sent("setup.import")
        #expect(imports.count == 1)
        #expect(imports.first?.params["handover"] == "yes")
        let read = try OpenedSetup(OldSetup(
            file: Data(base64Encoded: imports.first?.params["data"] ?? "") ?? Data(),
            passphrase: imports.first?.params["passphrase"] ?? "", settings: [:], push: nil, accounts: 1,
            phoneContacts: []))
        #expect(Set(read.parts.keys) == ["accounts", "subscriptions"])
        let text = String(data: try JSONSerialization.data(withJSONObject: read.parts), encoding: .utf8) ?? ""
        #expect(!text.contains("Unsent quarterly figures"))
        #expect(app.handover.screen == .moved)
        #expect(!app.handover.pending)
        #expect(!FileManager.default.fileExists(atPath: phone.storeURL.path))
        app.handover.seen()
        #expect(app.handover.screen == nil)
    }

    /// A handover cut short (the push registry never reached the engine) keeps the old store and
    /// keychain items; the next start brings the same accounts again, by the same ids (the engine
    /// adds an account it holds by its id once), and then removes them.
    @Test @MainActor func testInterruptedHandoverResumes() async throws {
        let phone = try OldPhone()
        let pat = try phone.account("pat@example.org")
        try phone.push(pat, email: "pat@example.org")
        let engine = HandedEngine()
        engine.fail("push.import_registry")
        let first = engine.app(phone)
        await first.startEngine()
        #expect(first.handover.pending)
        #expect(FileManager.default.fileExists(atPath: phone.storeURL.path))
        #expect(phone.keychain.keys.contains { $0.account == pat.uuidString })

        engine.fail(nil)
        let again = engine.app(phone)
        await again.startEngine()
        #expect(!again.handover.pending)
        #expect(!FileManager.default.fileExists(atPath: phone.storeURL.path))
        let imports = await engine.sent("setup.import")
        #expect(imports.count == 2)
        let ids = try imports.map { request in
            let setup = try OpenedSetup(OldSetup(
                file: Data(base64Encoded: request.params["data"] ?? "") ?? Data(),
                passphrase: request.params["passphrase"] ?? "", settings: [:], push: nil, accounts: 1, phoneContacts: []))
            return setup.list("accounts", "accounts").compactMap {
                (($0["account"] as? [String: Any])?["id"] as? [String: Any])?["raw"] as? String
            }
        }
        #expect(ids == [[pat.uuidString], [pat.uuidString]])
        #expect(await engine.sent("push.import_registry").count == 2)
    }

    /// Before the phone's first unlock the keychain cannot be read: nothing is handed over (never
    /// accounts without their secrets) and everything stays; the unlock goes on with it.
    @Test @MainActor func testHandoverWaitsForUnlock() async throws {
        let phone = try OldPhone()
        _ = try phone.account("pat@example.org")
        phone.keychain.isLocked = true
        let engine = HandedEngine()
        let app = engine.app(phone)
        await app.startEngine()
        #expect(await engine.sent("setup.import").isEmpty)
        #expect(app.handover.pending)
        #expect(app.handover.screen == nil)
        #expect(FileManager.default.fileExists(atPath: phone.storeURL.path))

        phone.keychain.isLocked = false
        await app.handover.protectedDataBecameAvailable()
        let imports = await engine.sent("setup.import")
        #expect(imports.count == 1)
        let read = try OpenedSetup(OldSetup(
            file: Data(base64Encoded: imports.first?.params["data"] ?? "") ?? Data(),
            passphrase: imports.first?.params["passphrase"] ?? "", settings: [:], push: nil, accounts: 1, phoneContacts: []))
        #expect(read.list("accounts", "accounts").first?["password"] as? String == "hunter2")
        #expect(!app.handover.pending)
    }

    /// Before the handover has run, the engine rightly has no account yet: Add account must not
    /// open as a first run then, over the accounts the handover is about to bring.
    @Test @MainActor func testAddAccountWaitsForTheHandoverToRun() async throws {
        let phone = try OldPhone()
        _ = try phone.account("pat@example.org")
        let engine = HandedEngine()
        let zone = engine.hold("sync.zone_changed")
        let app = engine.app(phone)
        app.appeared()
        let start = Task { await app.startEngine() }
        await zone.reached()
        // Something reads the accounts while the start has not reached the handover yet.
        await app.reloadEngineAccounts()
        #expect(!app.isAddingAccount)
        zone.release()
        await start.value
        #expect(await engine.sent("setup.import").count == 1)
        #expect(!app.isAddingAccount)
    }

    /// A second start of the reading (the app came back to the front) while the first is still
    /// handing over reads nothing of its own: the engine's empty account list then would show
    /// "no account" under the upgrade's screen until the first is done.
    @Test @MainActor func testAReadingAgainWaitsForTheHandoverUnderWay() async throws {
        let phone = try OldPhone()
        _ = try phone.account("pat@example.org")
        let engine = HandedEngine()
        let handing = engine.hold("setup.import")
        let app = engine.app(phone)
        let start = Task { await app.startEngine() }
        await handing.reached()
        await app.engineAnswered()
        #expect(!app.engineAccountsRead)
        #expect(!app.hasNoAccount)
        handing.release()
        await start.value
        #expect(app.engineAccountsRead)
    }

    /// The first run's Add account, open when the handover brings the accounts, closes: the owner
    /// is not kept on a screen that cannot be left while the accounts are there.
    @Test @MainActor func testTheFirstRunClosesWhenTheHandoverBringsTheAccounts() async throws {
        let phone = try OldPhone()
        _ = try phone.account("pat@example.org")
        let engine = HandedEngine()
        let app = engine.app(phone)
        app.isAddingAccount = true
        #expect(app.addingFirstAccount)
        await app.startEngine()
        #expect(!app.handover.pending)
        #expect(!app.isAddingAccount)
    }

    /// A phone the Swift engine never ran on has nothing to hand over: nothing is read, sent or shown.
    @Test @MainActor func testNoOldStoreNoHandover() async throws {
        let phone = try OldPhone()
        #expect(try phone.handover().readOldSetup() == nil)
        let engine = HandedEngine()
        let app = engine.app(phone)
        await app.startEngine()
        #expect(await engine.sent("setup.import").isEmpty)
        #expect(await engine.sent("push.import_registry").isEmpty)
        let set = await engine.settingsSet()
        #expect(set["focused"] == nil && set["default_account"] == nil)
        #expect(app.handover.screen == nil)
        #expect(!app.handover.pending)
    }
}
