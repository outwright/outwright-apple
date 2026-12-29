// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

private struct ItemsAnswer: Decodable, Sendable {
    let items: [SetupItem]?
}

private struct WordsAnswer: Decodable, Sendable {
    let words: [String]?
}

/// How far a passphrase being typed has got toward what a setup file needs (`setup.strength`):
/// `share` in percent, 0 to 100, and `enough` once a file made with it would take it.
public struct PassphraseStrength: Decodable, Sendable, Equatable {
    public let share: Int
    public let enough: Bool

    public init(share: Int, enough: Bool) {
        self.share = share
        self.enough = enough
    }
}

private struct ExportAnswer: Decodable, Sendable {
    let download: String
    let size: Int
    let items: [SetupItem]?
}

private struct DownloadPiece: Decodable, Sendable {
    let data: String?
}

extension EngineClient {
    /// The most a setup file can be: the format's 16 MiB.
    public static let setupFileLimit = 16 << 20

    /// What a setup made now would carry, read without a secret (`setup.items`).
    public func setupItems() async throws(ClientError) -> [SetupItem] {
        try await call("setup.items", as: ItemsAnswer.self).value.items ?? []
    }

    /// At most four words of the passphrase's list that begin with `prefix`, never a hyphenated one
    /// (`setup.words`): suggestions while a passphrase is typed.
    public func passphraseWords(prefix: String) async throws(ClientError) -> [String] {
        try await call("setup.words", ["prefix": prefix], as: WordsAnswer.self).value.words ?? []
    }

    /// How far `passphrase`, being typed, has got toward what a setup file needs (`setup.strength`);
    /// the share is held to 0 through 100.
    public func passphraseStrength(_ passphrase: String) async throws(ClientError) -> PassphraseStrength {
        let read = try await call("setup.strength", ["passphrase": passphrase], as: PassphraseStrength.self).value
        return PassphraseStrength(share: min(100, max(0, read.share)), enough: read.enough)
    }

    /// Makes a setup file (`setup.export`) locked with the owner's own passphrase, and reads it whole
    /// through its download.
    public func exportSetup(passphrase: String) async throws(ClientError) -> SetupExport {
        let made = try await call("setup.export", ["passphrase": passphrase], as: ExportAnswer.self).value
        guard made.size >= 0, made.size <= Self.setupFileLimit else { throw .malformed }
        var file = Data()
        // Each piece moves the offset on; a download that stops giving before its size ends. An
        // empty file is one empty last piece, read to end the download.
        var pieces = 0
        repeat {
            pieces += 1
            guard pieces <= Self.setupFileLimit / 1024 else { throw .malformed }
            let piece = try await call(
                "transfer.download", ["download": made.download, "offset": String(file.count)], as: DownloadPiece.self
            ).value
            guard let bytes = Data(base64Encoded: piece.data ?? ""), !bytes.isEmpty || made.size == 0 else {
                throw .malformed
            }
            file.append(bytes)
        } while file.count < made.size
        guard file.count == made.size else { throw .malformed }
        return SetupExport(file: file, items: made.items ?? [])
    }

    /// Brings a setup file here (`setup.import`): given whole when it fits one piece, else by
    /// `transfer.upload` in pieces. Its questions go to `ask`, one at a time.
    public func importSetup(
        _ file: Data, passphrase: String, ask: @escaping SetupAsker
    ) async throws(ClientError) -> SetupReport {
        var params = ["passphrase": passphrase]
        if file.count <= Self.uploadPiece {
            params["data"] = file.base64EncodedString()
        } else {
            params["upload"] = try await upload(file)
        }
        return try await asking("setup.import", params, as: SetupReport.self, ask: ask)
    }

    /// The phone's handover (`setup.import` with `handover`): the Swift engine's own setup brought
    /// to the engine on the owner's own connection, which asks nothing. A question put all the same
    /// is cancelled, never answered for the owner.
    public func importSetupHandover(_ file: Data, passphrase: String) async throws(ClientError) -> SetupReport {
        var params = ["passphrase": passphrase, "handover": "yes"]
        if file.count <= Self.uploadPiece {
            params["data"] = file.base64EncodedString()
        } else {
            params["upload"] = try await upload(file)
        }
        return try await asking("setup.import", params, as: SetupReport.self, ask: { _ in .cancel })
    }

    /// Brings a setup here from another device (`setup.pair`): without a code this side makes
    /// one, told to `step` with each step of the move as it comes; with the other device's code it
    /// finds that device. Its setup questions go to `ask`, and an ask of any other kind to
    /// `others` (a module's own, put while the devices are connected); nil refuses those.
    public func pairSetup(
        code: String? = nil, step: @escaping @Sendable (SetupStep) -> Void, ask: @escaping SetupAsker,
        others: AskHandler? = nil
    ) async throws(ClientError) -> SetupPairing {
        try await move("setup.pair", code: code, step: step, ask: ask, others: others)
    }

    /// Sends this device's setup to another device (`setup.send`), as `pairSetup` brings one here.
    public func sendSetup(
        code: String? = nil, step: @escaping @Sendable (SetupStep) -> Void, ask: @escaping SetupAsker,
        others: AskHandler? = nil
    ) async throws(ClientError) -> SetupPairing {
        try await move("setup.send", code: code, step: step, ask: ask, others: others)
    }

    private func move(
        _ command: String, code: String?, step: @escaping @Sendable (SetupStep) -> Void, ask: @escaping SetupAsker,
        others: AskHandler?
    ) async throws(ClientError) -> SetupPairing {
        let params = code.map { ["code": $0] } ?? [:]
        return try await asking(
            command, params, as: SetupPairing.self, ask: ask, others: others,
            progress: { event in if let told = Self.step(event) { step(told) } })
    }

    /// Runs a setup command whose questions this client puts to the owner (`expect_owner`), and
    /// reads its payload; a module's command that asks as a setup's import does runs through it too.
    public func asking<R: Decodable & Sendable>(
        _ command: String, _ params: [String: String], as type: R.Type, ask: @escaping SetupAsker,
        others: AskHandler? = nil, progress: (@Sendable (EngineEvent) -> Void)? = nil
    ) async throws(ClientError) -> R {
        let end = try await run(
            CommandRequest(command: command, params: params, expectOwner: true), progress: progress,
            ask: Self.setupAsks(ask, others: others))
        guard let value = (end.payload ?? .object([:])).decode(type) else { throw .malformed }
        return value
    }

    /// The step a progress event tells; nil for a note alone, or a step of a newer engine.
    static func step(_ event: EngineEvent) -> SetupStep? {
        guard event.type == "progress", let payload = event.payload else { return nil }
        if let code = payload["pairing_code"]?.string { return .code(code) }
        switch payload["step"]?.string {
        case "finding": return .finding(device: payload["device"]?.string ?? "")
        case "connected": return .connected
        case "sent": return .sent
        default: return confirming(payload)
        }
    }

    /// The steps of a move once the devices are connected: the code shown, a sign-in to approve here,
    /// or one waited for; nil for any other.
    private static func confirming(_ payload: JSONValue) -> SetupStep? {
        switch payload["step"]?.string {
        case "confirm":
            guard let code = payload["code"]?.string, !code.isEmpty else { return nil }
            return .confirm(code: code)
        case "approve":
            guard let uri = payload["uri"]?.string, let page = URL(string: uri), page.scheme == "https" else {
                return nil
            }
            return .approve(
                page: page, userCode: payload["userCode"]?.string ?? "", account: payload["account"]?.string ?? "")
        case "approving": return .approving
        default: return nil
        }
    }

    /// A command's handler for its setup questions: each is read and put to `ask`; one that does
    /// not read is stopped (never parked unanswered), and a question of another kind goes to
    /// `others`, refused when there is none.
    static func setupAsks(_ ask: @escaping SetupAsker, others: AskHandler?) -> AskHandler {
        { question in
            guard question.kind == "setup" else { return await others?(question) }
            guard let read = question.report?.decode(SetupQuestion.self) else { return SetupAnswer.cancel.engineAnswer }
            return await ask(read).engineAnswer
        }
    }
}
