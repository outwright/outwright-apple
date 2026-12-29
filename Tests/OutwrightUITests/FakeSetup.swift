// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization

@testable import OutwrightUI

/// The setup's item is the engine's; the Swift sync's of the same name is not these screens'.
typealias SetupItem = OutwrightClient.SetupItem

/// The engine's setup commands for the screens' tests, answered as `protocol.md` has
/// them (Setup, The setup questions): just enough of each for the screens to be driven, and nothing
/// the engine decides beyond what a test sets. A direct move waits for the test to say what the
/// other device does (`arrive`, `fail`).
final class FakeSetup: Sendable {
    struct Difference: Sendable {
        var kind: String
        var account: String
        var id: String
    }

    struct State: Sendable {
        /// What a setup carries, and what a file or a move brings here.
        var items = FakeSetup.twoAccounts
        /// The device the setup came from, and when it was made.
        var device = "Old phone"
        var created = "2026-11-20T10:00:00Z"
        var notInThisBuild: [String] = []
        /// The file setup.export makes, and the one setup.import opens.
        var file = Data("a setup file".utf8)
        var passphrase = FakeSetup.passphrase
        /// The failure setup.export ends with, by its name; "" for one without a name.
        var exportFailure: String?
        /// The differences asked after the list, of the accounts left on.
        var differences: [Difference] = []
        /// The accounts left off the last time.
        var leftOff: [String] = []
        /// The accounts that came with saving their contacts to the phone on.
        var savesContactsToPhone: [String] = []
        /// Every question put (its kind) and the answer it got, in order.
        var asked: [String] = []
        var answers: [EngineAnswer] = []
        /// What setup.import was given.
        var imports: [[String: String]] = []
        /// What setup.export was given.
        var exports: [[String: String]] = []
        /// The other device in a direct move: it arrived (connected), or the move fails with this
        /// failure by its name ("" for one without a name), before or after connecting.
        var arrived = false
        var failure: String?
        var failAfterConnecting: String?
        /// The other device waits after connecting until this is false, as one whose owner confirms.
        var holdAfterConnecting = false
        /// The sending side holds once it has shown the confirmation code, until the test lets it go on.
        var holdAfterCode = false
        /// The receiving device's name, as the sending side's question has it.
        var receiver = "New phone"
        /// The engine's error code `setup.send` is refused with; nil: it is not.
        var refuseSend: String?
        /// The failure the sending side ends with once the setup went; nil sends.
        var failAfterSending: String?
        /// The vault's presence is asked (another module's ask): sending, after the go-ahead;
        /// receiving, once connected. Declined, the move fails as the engine's does.
        var presenceAfterUse = false
        /// How many jobs were cancelled (their session's cancel), and which: by job id, each job's session.
        var cancelled = 0
        var cancelledJobs: Set<String> = []
        /// How many times the app renewed push.
        var pushRenewals = 0
        /// The confirmation code of a direct move: the sending side tells it once connected, the
        /// receiving side is asked for it; nil asks none (an engine before the code).
        var confirmationCode: String?
        /// The failure the sending side ends with after it showed the code: the code typed on the
        /// other device was wrong.
        var failAfterConfirm: String?
        /// The sign-in the other device asks to be approved here once the setup went (page, user
        /// code, account), or the receiving side waits for once it is brought here.
        var approve: (page: String, userCode: String, account: String)?
        /// The accounts the list fixes, and those that fail to restore.
        var fixed: [String] = []
        var failToRestore: [String] = []
    }

    static let twoAccounts = [
        SetupItem(kind: .account, label: "pat@example.org"), SetupItem(kind: .account, label: "lee@example.org")
    ]
    static let passphrase = "abacus-abdomen-abdominal-abide-abiding-ability-ablaze-able"
    /// The codes the fake reads: one a receiving device shows, one a sending device shows, one of a
    /// newer version.
    static let receivingCode = "OWSETUP:receiving"
    static let sendingCode = "OWSETUP:sending"
    static let newerCode = "OWSETUP:newer"
    static let olderCode = "OWSETUP:older"
    static let shownCode = "OWSETUP:shown"
    /// The code a device that sends shows (what `setup.send` without a code makes).
    static let shownSendingCode = "OWSETUP:shown-sending"

    let held: Mutex<State>
    let engine = ScriptedEngine()
    private let started = Mutex<EngineClient?>(nil)

    init(_ state: State = State()) {
        held = Mutex(state)
    }

    var state: State { held.withLock { $0 } }

    func change(_ body: (inout State) -> Void) {
        held.withLock { body(&$0) }
    }

    /// The other device connects to the code shown.
    func arrive() { change { $0.arrived = true } }

    /// The move fails with the failure named (protocol.md, a setup that fails).
    func fail(_ failure: String) { change { $0.failure = failure } }

    /// A started client on this engine.
    func client() async throws -> EngineClient {
        if let client = started.withLock({ $0 }) { return client }
        await answerCommands()
        let client = EngineClient(connection: engine, name: "test", version: "1")
        _ = try await client.start()
        started.withLock { $0 = client }
        return client
    }

    /// The engine answers the setup commands, for a client started elsewhere (an app's).
    func answerCommands() async {
        let engine = engine
        await engine.setSessionScript { [self] request, _, session in
            await self.answer(request, session: session)
        }
        await engine.setCancelHandler { [self] session in
            self.change {
                $0.cancelled += 1
                $0.cancelledJobs.insert(session)
            }
        }
    }

    // MARK: - The commands

    private func answer(_ request: CommandRequest, session: String) async -> [JSONValue] {
        switch request.command {
        case "setup.items":
            return [ScriptedEngine.result(.object(["items": Self.json(state.items)]))]
        case "setup.words":
            // The passphrase's own words stand in for the list.
            let prefix = (request.params["prefix"] ?? "").lowercased()
            let words = Self.passphrase.split(separator: "-").map(String.init).filter { $0.hasPrefix(prefix) }
            return [ScriptedEngine.result(.object(["words": .array(words.prefix(4).map { .string($0) })]))]
        case "setup.strength":
            // Seven words or more are enough, as a sentence is for the engine; each word gets further.
            let words = (request.params["passphrase"] ?? "").split(whereSeparator: { $0 == " " || $0 == "-" }).count
            return [ScriptedEngine.result(.object([
                "share": .number(Double(min(100, words * 100 / 7))), "enough": .bool(words >= 7)
            ]))]
        case "setup.export":
            return export(request)
        case "transfer.download":
            return download(request)
        case "setup.import":
            return await importFile(request, session: session)
        case "setup.pair":
            return await receive(request, session: session)
        case "setup.send":
            return await send(request, session: session)
        case "push.renew":
            // The app's own renewal, as an engine with push answers it: finished.
            change { $0.pushRenewals += 1 }
            return [ScriptedEngine.result(.object(["deferred": .bool(false)]))]
        default:
            return [ScriptedEngine.error("unknown_command")]
        }
    }

    /// The passphrase is the owner's own: the engine makes none, refuses none given, and refuses one
    /// it finds too easy to guess (here, one of fewer than ten characters).
    private func export(_ request: CommandRequest) -> [JSONValue] {
        change { $0.exports.append(request.params) }
        let state = state
        if let failure = state.exportFailure { return [Self.failed("setup.export", failure)] }
        let given = request.params["passphrase"] ?? ""
        if given.isEmpty { return [Self.refused("notAPassphrase")] }
        if given.count < 10 { return [Self.refused("weakPassphrase")] }
        return [ScriptedEngine.result(.object([
            "download": .string("d1"), "size": .number(Double(state.file.count)), "items": Self.json(state.items)
        ]))]
    }

    private func download(_ request: CommandRequest) -> [JSONValue] {
        let file = state.file
        let offset = Int(request.params["offset"] ?? "") ?? 0
        let piece = Data(file.dropFirst(offset).prefix(5))
        return [ScriptedEngine.result(.object([
            "data": .string(piece.base64EncodedString()), "offset": .number(Double(offset)),
            "size": .number(Double(file.count))
        ]))]
    }

    private func importFile(_ request: CommandRequest, session: String) async -> [JSONValue] {
        change { $0.imports.append(request.params) }
        let state = state
        // Eight words (six from an older file) are read in any case and spacing; anything else as typed.
        let typed = (request.params["passphrase"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return [Self.refused("notAPassphrase")] }
        let parts = typed.lowercased().split(whereSeparator: { $0 == "-" || $0.isWhitespace })
        let words = [6, 8].contains(parts.count) ? parts.joined(separator: "-") : typed
        guard words == state.passphrase else { return [Self.failed("setup.import", "wrongPassphrase")] }
        guard Data(base64Encoded: request.params["data"] ?? "") == state.file else {
            return [Self.failed("setup.import", "malformed")]
        }
        return await bringHere(session: session, source: "file", command: "setup.import") { report in
            ScriptedEngine.result(report)
        }
    }

    /// The list, then each difference of the accounts left on, then the report.
    private func bringHere(
        session: String, source: String, command: String, finish: (JSONValue) -> JSONValue
    ) async -> [JSONValue] {
        let state = state
        var leaving: Set<String> = Set(state.leftOff)
        if !state.items.isEmpty {
            let list = await ask(session, [
                "kind": .string("list"), "source": .string(source), "device": .string(state.device),
                "created": .string(state.created), "items": Self.json(state.items),
                "leftOff": .array(state.leftOff.map { .string($0) }),
                "notInThisBuild": .array(state.notInThisBuild.map { .string($0) }),
                "fixed": .array(state.fixed.map { .string($0) }),
                "title": Self.wording("Import", "Läs in")
            ])
            guard list.text == "use" else { return [Self.declined(command)] }
            leaving = Set(list.leaveOff.map { $0.lowercased() })
        }
        var replaced: [SetupItem] = []
        for difference in state.differences where !leaving.contains(difference.account) {
            let answer = await ask(session, [
                "kind": .string(difference.kind), "source": .string(source), "part": .string("accounts"),
                "id": .string(difference.id), "account": .string(difference.account),
                "title": Self.wording("Different on this device", "Annorlunda på den här enheten"),
                "text": Self.wording(
                    "The \(difference.kind) for \(difference.account) is different. Use it here?",
                    "\(difference.kind) för \(difference.account) är annorlunda."),
                "use": Self.wording("Use it", "Använd"),
                "keep": Self.wording("Keep this one", "Behåll den här enhetens")
            ])
            switch answer.text {
            case "use": replaced.append(SetupItem(kind: .account, label: difference.account))
            case "keep": continue
            default: return [Self.declined(command)]
            }
        }
        let added = state.items.filter { !leaving.contains($0.label) && !state.failToRestore.contains($0.label) }
        let skipped = state.items.filter { leaving.contains($0.label) }
            .map { JSONValue.object(["item": Self.json($0), "reason": .string("leftOff")]) }
            + state.items.filter { state.failToRestore.contains($0.label) }
            .map { JSONValue.object(["item": Self.json($0), "reason": .string("failed")]) }
        let saving = added.filter { state.savesContactsToPhone.contains($0.label) }
        return [finish(.object([
            "added": Self.json(added), "skipped": .array(skipped), "replaced": Self.json(replaced),
            "savesContactsToPhone": Self.json(saving)
        ]))]
    }

    private func receive(_ request: CommandRequest, session: String) async -> [JSONValue] {
        if let code = request.params["code"] {
            // Scanning the code a sending device shows.
            switch code {
            case Self.shownSendingCode: break
            case Self.receivingCode: return [Self.refused("notThisWay")]
            case Self.newerCode: return [Self.refused("newerCode")]
            case Self.olderCode: return [Self.refused("olderCode")]
            default: return [Self.refused("notACode")]
            }
            await engine.emit(Self.job(Self.step("finding", device: "Lee's Mac"), session), session: session)
        } else {
            await engine.emit(
                Self.job(ScriptedEngine.progress("Scan", payload: .object(["pairing_code": .string(Self.shownCode)])), session),
                session: session)
        }
        guard await waitForTheOtherDevice(session) else {
            if let failure = state.failure { return [Self.failed("setup.pair", failure)] }
            return [Self.failed("setup.pair", "")]
        }
        await engine.emit(Self.step("connected"), session: session)
        // Until the test lets it go on; a hang guard bounds a test that never does.
        _ = try? await waitUntilAsync("the other device let go after connecting") {
            !self.state.holdAfterConnecting || self.state.cancelledJobs.contains(session)
        }
        if let failure = state.failAfterConnecting { return [Self.failed("setup.pair", failure)] }
        if state.presenceAfterUse {
            let reply = await engine.ask(
                .object(["id": .string("p"), "kind": .string("presence"), "text": .string("…"), "report": .object([:])]),
                session: session)
            if reply["text"]?.string == "cancel" || reply == .null {
                // The other device's move ends with it: a new code waits for it to scan again.
                change { $0.arrived = false }
                return [Self.failed("setup.pair", "")]
            }
        }
        if let expected = state.confirmationCode {
            let typed = await ask(session, [
                "kind": .string("code"), "source": .string("device"),
                "title": Self.wording("Enter the code shown on your other device", "Ange koden som visas på din andra enhet")
            ])
            guard typed.text != "cancel" else { return [Self.declined("setup.pair")] }
            guard typed.text == expected else { return [Self.failed("setup.pair", "wrongCode")] }
        }
        let device = state.device
        // The other device leaving while the owner is asked ends the move: a failure set meanwhile.
        let asking = Task { await self.bringHere(session: session, source: "device", command: "setup.pair") { $0 } }
        let ended = await firstOf(asking, session: session) { self.state.failure }
        guard case .some(let report) = ended else {
            return [Self.failed("setup.pair", state.failure ?? "")]
        }
        guard let end = report.first, end["type"] == nil else { return report }
        if state.approve != nil {
            await engine.emit(Self.step("approving"), session: session)
            // Until the test lets it go on: the other device's owner approves meanwhile.
            _ = try? await waitUntilAsync("the approval") { self.state.approve == nil || self.state.cancelledJobs.contains(session) }
        }
        return [ScriptedEngine.result(.object(["sent": .bool(false), "device": .string(device), "report": end]))]
    }

    private func send(_ request: CommandRequest, session: String) async -> [JSONValue] {
        if let code = state.refuseSend { return [ScriptedEngine.error(code)] }
        switch request.params["code"] {
        case nil:
            // No code: this device shows one, which says it sends.
            await engine.emit(
                Self.job(ScriptedEngine.progress("Scan", payload: .object(["pairing_code": .string(Self.shownSendingCode)])), session),
                session: session)
        case Self.receivingCode?:
            await engine.emit(Self.job(Self.step("finding", device: "Lee's iPad"), session), session: session)
        case Self.sendingCode?: return [Self.refused("notThisWay")]
        case Self.newerCode?: return [Self.refused("newerCode")]
        case Self.olderCode?: return [Self.refused("olderCode")]
        default: return [Self.refused("notACode")]
        }
        guard await waitForTheOtherDevice(session) else { return [Self.failed("setup.send", state.failure ?? "")] }
        await engine.emit(Self.step("connected"), session: session)
        let state = state
        if let code = state.confirmationCode {
            await engine.emit(
                ScriptedEngine.progress("Type the code", payload: .object(["step": .string("confirm"), "code": .string(code)])),
                session: session)
            if let failure = state.failAfterConfirm { return [Self.failed("setup.send", failure)] }
            _ = try? await waitUntilAsync("the code let go") {
                !self.state.holdAfterCode || self.state.cancelledJobs.contains(session)
            }
        }
        let asking = Task {
            await self.ask(session, [
                "kind": .string("send"), "source": .string("device"), "device": .string(state.receiver),
                "items": Self.json(state.items), "title": Self.wording("Send", "Skicka")
            ])
        }
        guard case .some(let answer) = await firstOf(asking, session: session, { self.state.failure }) else {
            return [Self.failed("setup.send", self.state.failure ?? "")]
        }
        guard answer.text == "use" else { return [Self.declined("setup.send")] }
        if state.presenceAfterUse {
            let reply = await engine.ask(
                .object(["id": .string("p"), "kind": .string("presence"), "text": .string("…"), "report": .object([:])]),
                session: session)
            if reply["text"]?.string == "cancel" || reply == .null { return [Self.failed("setup.send", "")] }
        }
        if let failure = state.exportFailure { return [Self.failed("setup.send", failure)] }
        await engine.emit(Self.step("sent"), session: session)
        if let failure = state.failAfterSending { return [Self.failed("setup.send", failure)] }
        if let approve = state.approve {
            await engine.emit(
                ScriptedEngine.progress("Approve", payload: .object([
                    "step": .string("approve"), "uri": .string(approve.page), "userCode": .string(approve.userCode),
                    "account": .string(approve.account)
                ])),
                session: session)
            // Until the test lets it go on: the other device's owner approves meanwhile.
            _ = try? await waitUntilAsync("the approval") { self.state.approve == nil || self.state.cancelledJobs.contains(session) }
        }
        return [ScriptedEngine.result(.object([
            "sent": .bool(true), "device": .string(state.receiver), "restored": .bool(true)
        ]))]
    }

    /// Waits for the other device until the test says it arrived (true), or that the move fails,
    /// or the job is cancelled (false); a hang guard bounds a test that says neither.
    private func waitForTheOtherDevice(_ session: String) async -> Bool {
        var arrived = false
        _ = try? await waitUntilAsync("the other device") {
            let state = self.state
            if state.failure != nil || state.cancelledJobs.contains(session) { return true }
            arrived = state.arrived
            return arrived
        }
        return arrived
    }

    /// What `work` answers, or nil when `failed` names a failure first or the job is cancelled.
    private func firstOf<T: Sendable>(
        _ work: Task<T, Never>, session: String, _ failed: @escaping @Sendable () -> String?
    ) async -> T? {
        let watching = Task { () -> Bool in
            // Ends with the work (cancelled), or a hang guard after a test that never ends it.
            do {
                try await waitUntilAsync("a failure or the job's cancel") {
                    failed() != nil || self.state.cancelledJobs.contains(session)
                }
            } catch {
                return false
            }
            return true
        }
        let done = Task { () -> T in
            let value = await work.value
            watching.cancel()
            return value
        }
        if await watching.value, failed() != nil || state.cancelledJobs.contains(session) {
            return nil
        }
        return await done.value
    }

    /// Puts a setup question and records it with its answer.
    private func ask(_ session: String, _ report: [String: JSONValue]) async -> EngineAnswer {
        change { $0.asked.append(report["kind"]?.string ?? "") }
        let reply = await engine.ask(
            .object(["id": .string("q"), "kind": .string("setup"), "text": .string("…"), "report": .object(report)]),
            session: session)
        let answer = EngineAnswer(
            text: reply["text"]?.string ?? "",
            leaveOff: (reply["leave_off"].flatMap { value -> [String]? in
                guard case .array(let list) = value else { return nil }
                return list.compactMap(\.string)
            }) ?? [])
        change { $0.answers.append(answer) }
        return answer
    }
}

/// The events and values the fake answers with.
extension FakeSetup {

    static func json(_ items: [SetupItem]) -> JSONValue {
        .array(items.map(json))
    }

    static func json(_ item: SetupItem) -> JSONValue {
        .object(["kind": .string(item.kind.rawValue), "label": .string(item.label)])
    }

    static func wording(_ english: String, _ swedish: String) -> JSONValue {
        .object(["en": .string(english), "sv": .string(swedish)])
    }

    /// A command's own failure, why in its payload ("" for none).
    static func failed(_ command: String, _ failure: String) -> JSONValue {
        let payload: JSONValue? = failure.isEmpty ? nil : .object(["failure": .string(failure)])
        return ScriptedEngine.error(command + "_failed", "", payload: payload)
    }

    /// A step of a move, told as the engine tells it.
    /// The event as the job of `session` sends it: each job its own id, so a cancel ends that job alone.
    static func job(_ event: JSONValue, _ session: String) -> JSONValue {
        guard case .object(var members) = event else { return event }
        members["job_id"] = .string(session)
        return .object(members)
    }

    static func step(_ name: String, device: String = "") -> JSONValue {
        var payload: [String: JSONValue] = ["step": .string(name)]
        if !device.isEmpty { payload["device"] = .string(device) }
        return ScriptedEngine.progress(name, payload: .object(payload))
    }

    static func refused(_ failure: String) -> JSONValue {
        ScriptedEngine.error("resolve_failed", "", payload: .object(["failure": .string(failure)]))
    }

    static func declined(_ command: String) -> JSONValue {
        ScriptedEngine.error("declined", "the owner stopped")
    }
}

/// The device's lock, answering as told.
struct FakeUnlock: DeviceUnlock {
    let outcome: UnlockOutcome
    init(answer: Bool) { outcome = answer ? .unlocked : .refused }
    init(outcome: UnlockOutcome) { self.outcome = outcome }
    func unlock(reason: String) async -> UnlockOutcome { outcome }
}

/// A device lock that holds the unlock until it is opened.
final class Gate: DeviceUnlock {
    private let state = Mutex<(open: Bool, asked: Bool)>((false, false))
    var asked: Bool { state.withLock { $0.asked } }
    func open() { state.withLock { $0.open = true } }

    func unlock(reason: String) async -> UnlockOutcome {
        state.withLock { $0.asked = true }
        // Until the test opens it; a hang guard bounds a test that never does.
        _ = try? await waitUntilAsync("the device lock opened") { self.state.withLock { $0.open } }
        return .unlocked
    }
}


/// A device lock that answers in the order given (the last answer repeating), counts the asks, and,
/// when held, keeps each ask waiting until the test lets it go.
final class QueuedUnlock: DeviceUnlock {
    private let state: Mutex<(answers: [UnlockOutcome], asks: Int, held: Bool, ended: Int)>
    init(_ answers: [UnlockOutcome], held: Bool = false) { state = Mutex((answers, 0, held, 0)) }
    var asks: Int { state.withLock { $0.asks } }
    /// The asks that have answered.
    var ended: Int { state.withLock { $0.ended } }
    func release() { state.withLock { $0.held = false } }

    func unlock(reason: String) async -> UnlockOutcome {
        state.withLock { $0.asks += 1 }
        _ = try? await waitUntilAsync("the device lock let go") { !self.state.withLock { $0.held } }
        return state.withLock { state in
            state.ended += 1
            guard let first = state.answers.first else { return .failed }
            if state.answers.count > 1 { state.answers.removeFirst() }
            return first
        }
    }
}
