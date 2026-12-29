// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The engine's writing for compose's tests, as `protocol.md` has `mail.compose`,
/// `mail.write`, `mail.people`, `mail.attachment` and `mail.delete`: each start answers what a test
/// set, each write is recorded and answered as the test says, and nothing is composed here.
actor FakeWriting {
    /// What `mail.compose` answers, by its `kind`; `new` with an `account` answers that account's
    /// signature from `signatures`.
    private var starts: [String: [String: JSONValue]] = [:]
    var signatures: [String: String] = [:]
    /// The signatures as HTML (`signature_html`), by the same keys; the text itself when not set.
    var signatureHTMLs: [String: String] = [:]
    /// `mail.compose` fails with this code.
    var startFailure: String?
    /// Each write takes the first of these codes and fails with it; none left, it is kept.
    private var writeFailures: [String] = []
    /// A send asks the owner's word (`owner_choice`) unless it comes with `chosen`.
    var asksUnencrypted = false
    var people: [MailAddress] = []
    /// The files `mail.attachment` gives, by index.
    var files: [Int: (name: String, type: String, data: Data)] = [:]
    /// `mail.delete` refuses the draft.
    var refusesDelete = false
    private(set) var writes: [(params: [String: String], chosen: Bool)] = []
    private var drafts = 0
    /// The commands whose next request is held unanswered until `release`.
    private var holding: Set<String> = []
    private var held: [String: [CheckedContinuation<Void, Never>]] = [:]

    /// Holds the command's next request unanswered until `release`: a test drives what happens
    /// meanwhile, with no clock.
    func hold(_ command: String) {
        holding.insert(command)
    }

    /// Answers once a request of the command is held.
    /// Throws `WaitRanOut` when none is held within the tests' hang guard.
    func whenHeld(_ command: String, fileID: String = #fileID, line: Int = #line) async throws {
        try await waitUntilAsync("a request of \(command) held", fileID: fileID, line: line) {
            !(self.held[command]?.isEmpty ?? true)
        }
    }

    /// Lets the command's held request answer, and holds no more of it.
    func release(_ command: String) {
        holding.remove(command)
        for waiting in held.removeValue(forKey: command) ?? [] { waiting.resume() }
    }

    private func holdIfAsked(_ command: String) async {
        guard holding.remove(command) != nil else { return }
        await withCheckedContinuation { continuation in
            held[command, default: []].append(continuation)
        }
    }

    func start(_ kind: String, _ payload: [String: JSONValue]) {
        starts[kind] = payload
    }

    func failWrites(_ codes: [String]) {
        writeFailures = codes
    }

    func setSignature(_ signature: String, for account: String, html: String? = nil) {
        signatures[account] = signature
        signatureHTMLs[account] = html
    }

    func setPeople(_ list: [MailAddress]) {
        people = list
    }

    func setFile(_ index: Int, name: String, type: String = "application/octet-stream", data: Data) {
        files[index] = (name, type, data)
    }

    func setAsksUnencrypted(_ asks: Bool) {
        asksUnencrypted = asks
    }

    func setRefusesDelete(_ refuses: Bool) {
        refusesDelete = refuses
    }

    func setStartFailure(_ code: String?) {
        startFailure = code
    }

    func script(_ request: CommandRequest, _ chosen: Bool) async -> [JSONValue] {
        let params = request.params
        await holdIfAsked(request.command)
        switch request.command {
        case "mail.compose":
            if let startFailure { return [ScriptedEngine.error(startFailure)] }
            let kind = params["kind"] ?? "new"
            // A start from a mailto link answers what the test set under "mailto".
            var payload = (params["mailto"] != nil ? starts["mailto"] : nil) ?? starts[kind]
                ?? ["account": .string(params["account"] ?? "a1"), "text": .string("\n\n")]
            if kind == "new", let account = params["account"] {
                payload["account"] = .string(account)
                // A sender's own signature is set under "<account>|<address>".
                let key = params["from"].map { account + "|" + $0 } ?? account
                if let from = params["from"] { payload["from"] = .object(["email": .string(from)]) }
                if let signature = signatures[key] ?? signatures[account] {
                    payload["signature"] = .string(signature)
                    payload["text"] = .string(signature.isEmpty ? "\n\n" : "\n\n" + signature + "\n")
                    payload["signature_html"] = .string(signatureHTMLs[key] ?? signatureHTMLs[account] ?? signature)
                }
            }
            return [ScriptedEngine.result(.object(payload))]
        case "mail.write":
            writes.append((params, chosen))
            if !writeFailures.isEmpty {
                return [ScriptedEngine.error(writeFailures.removeFirst())]
            }
            let send = params["send"] == "yes"
            if send, asksUnencrypted, !chosen {
                return [ScriptedEngine.error(
                    "owner_choice", "Send it unencrypted?", payload: .object(["unencrypted": .bool(true)]))]
            }
            let draft: String
            if params["kind"] == "draft", let id = params["id"] {
                draft = id
            } else {
                drafts += 1
                draft = "m\(900 + drafts)"
            }
            var answer: [String: JSONValue] = ["draft": .string(draft), "sent": .bool(send)]
            if send { answer["pending"] = .string("p\(writes.count)") }
            return [ScriptedEngine.result(.object(answer))]
        case "mail.people":
            let list = people.map { person -> JSONValue in
                var members: [String: JSONValue] = ["email": .string(person.email)]
                if let name = person.name { members["name"] = .string(name) }
                return .object(members)
            }
            return [ScriptedEngine.result(.object(["people": .array(list)]))]
        case "mail.attachment":
            guard let file = files[Int(params["index"] ?? "") ?? -1] else { return [ScriptedEngine.error("not_found")] }
            return [ScriptedEngine.result(.object([
                "id": .string(params["id"] ?? ""), "index": .number(Double(Int(params["index"] ?? "") ?? 0)),
                "name": .string(file.name), "type": .string(file.type), "size": .number(Double(file.data.count)),
                "data": .string(file.data.base64EncodedString())
            ]))]
        case "mail.delete":
            let id = params["ids"] ?? ""
            let outcome: JSONValue = refusesDelete
                ? .object(["id": .string(id), "outcome": .string("failed"), "code": .string("server_failed")])
                : .object(["id": .string(id), "outcome": .string("ok")])
            return [ScriptedEngine.result(.object(["results": .array([outcome])]))]
        default:
            return [ScriptedEngine.result(.object([:]))]
        }
    }
}

/// Compose over a fake engine's writing.
@MainActor
struct ComposeRig {
    static let anna = ComposeAccount(id: "a1", name: "Anna", email: "anna@example.org")
    static let bo = ComposeAccount(id: "a2", name: "Bo", email: "bo@other.example")

    let writing: FakeWriting
    let engine: ScriptedEngine
    let client: EngineClient

    static func make(_ build: (FakeWriting) async -> Void = { _ in }) async throws -> ComposeRig {
        let writing = FakeWriting()
        await build(writing)
        let engine = ScriptedEngine { request, chosen in await writing.script(request, chosen) }
        let client = AppModel.engineClient(engine)
        _ = try await client.start()
        return ComposeRig(writing: writing, engine: engine, client: client)
    }

    /// The account as the protection's screens take it.
    static func modelAccount(_ id: String) -> EngineAccount {
        EngineAccount(
            id: id, name: id, address: "\(id)@example.org", provider: "standard", sync: AccountSync(state: nil, pending: 0))
    }

    /// The model compose opens for the request; nil when the engine could not start it.
    func start(
        _ kind: ComposeRequest.Kind = .new, accounts: [ComposeAccount] = [anna], accountInView: String? = nil,
        defaultAccount: String? = nil, protectionUI: (any ProtectionUI)? = nil,
        protectionScreens: [any ProtectionUI] = [], limit: Int = ComposeModel.maxAttachmentBytes
    ) async -> ComposeModel? {
        await ComposeModel.start(
            request: ComposeRequest(kind: kind), client: client, accounts: accounts, accountInView: accountInView,
            defaultAccount: defaultAccount, protectionUI: protectionUI, protectionScreens: protectionScreens,
            protectionAccount: Self.modelAccount, attachmentLimit: limit)
    }

    func model(
        _ kind: ComposeRequest.Kind = .new, accounts: [ComposeAccount] = [anna], accountInView: String? = nil,
        defaultAccount: String? = nil, protectionUI: (any ProtectionUI)? = nil,
        protectionScreens: [any ProtectionUI] = [], limit: Int = ComposeModel.maxAttachmentBytes
    ) async throws -> ComposeModel {
        try #require(
            await start(
                kind, accounts: accounts, accountInView: accountInView, defaultAccount: defaultAccount,
                protectionUI: protectionUI, protectionScreens: protectionScreens, limit: limit))
    }

    /// What the last write asked the message to go with, and whether it carried the owner's yes.
    func lastProtect() async -> (protect: String?, chosen: Bool)? {
        await writing.writes.last.map { ($0.params["protect"], $0.chosen) }
    }

    /// The params of every `mail.write`, in order.
    func writes() async -> [[String: String]] {
        await writing.writes.map(\.params)
    }

    /// The commands of this name run so far.
    func commands(_ name: String) async -> [CommandRequest] {
        await engine.commands.filter { $0.command == name }
    }
}

/// A list of addresses as JSON, as the engine answers them.
func addressesJSON(_ emails: String...) -> JSONValue {
    .array(emails.map { .object(["email": .string($0)]) })
}
