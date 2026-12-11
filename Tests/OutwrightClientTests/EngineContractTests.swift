// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

/// The client and its fakes are held to the Go engine's contract (`EngineContract`, from the
/// engine's golden): a command, a param or a field the engine has not fails here or in the test
/// that uses it, instead of passing against a fake that took it.
@Suite struct EngineContractTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    @Test func theEnginesContractIsHere() throws {
        let contract = try #require(EngineContract.current)
        #expect(contract.commands["mail.search"] != nil)
        #expect(contract.fields.contains("messages"))
    }

    /// A misspelt param, an unknown command and a missing required param are answered as the
    /// engine answers them, so the call fails in the test.
    @Test func theFakeRefusesWhatTheEngineRefuses() async throws {
        let engine = ScriptedEngine()
        let client = EngineClient(connection: engine, name: "test", version: "1")
        _ = try await client.start()
        func code(_ request: CommandRequest) async -> String? {
            do throws(ClientError) {
                return try await client.run(request).type
            } catch {
                guard case .engine(let code, _, _) = error else { return "\(error)" }
                return code
            }
        }
        #expect(await code(CommandRequest(command: "mail.search", params: ["querry": "budget"])) == "resolve_failed")
        #expect(await code(CommandRequest(command: "mail.serch")) == "unknown_command")
        #expect(await code(CommandRequest(command: "mail.rows")) == "resolve_failed", "ids is required")
        #expect(await code(CommandRequest(command: "mail.search", params: ["server": "true"])) == "resolve_failed")
        #expect(await code(CommandRequest(command: "mail.search", params: ["query": "budget", "server": "yes"])) == "result")
    }

    /// An answer a fake makes with a field the engine never sends is answered `contract_broken`.
    @Test func theFakeAnswersNoFieldTheEngineHasNot() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["mesages": .array([])]))] }
        let client = EngineClient(connection: engine, name: "test", version: "1")
        _ = try await client.start()
        await #expect(throws: ClientError.engine(code: "contract_broken", message: "mail.search's answer carries fields the engine has not: [\"mesages\"]", payload: nil)) {
            _ = try await client.run(CommandRequest(command: "mail.search"))
        }
    }

    /// Every key the client decodes an engine answer by (its CodingKeys) is a field the engine
    /// sends: a misspelt one would decode nothing, silently.
    @Test func theClientDecodesOnlyFieldsTheEngineSends() throws {
        let contract = try #require(EngineContract.current)
        // The transport's own framing (JSON-RPC and ACP), and what the app keeps for itself (Do Not
        // Disturb in the shared defaults), is no command's answer.
        let framing: Set<String> = ["Wire.swift", "EngineClient.swift", "EngineConnection.swift", "DoNotDisturb.swift"]
        let folder = Self.root.appendingPathComponent("Sources/OutwrightClient")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && !framing.contains($0.lastPathComponent) }
        var stray: [String] = []
        var checked = 0
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for key in Self.codingKeys(in: text) + Self.decodedProperties(in: text) {
                checked += 1
                if !contract.fields.contains(key) { stray.append("\(file.lastPathComponent): \(key)") }
            }
        }
        #expect(checked > 100, "the scan found the client's keys")
        #expect(stray.isEmpty, "keys the engine never sends: \(stray)")
    }

    /// The stored properties of every Decodable struct without CodingKeys of its own, which decode
    /// by their names.
    static func decodedProperties(in text: String) -> [String] {
        var names: [String] = []
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            guard line.contains("struct "), line.contains("Decodable") || line.contains("Codable"),
                line.trimmingCharacters(in: .whitespaces).hasSuffix("{")
            else { continue }
            var depth = 1
            var body: [String] = []
            while index < lines.count, depth > 0 {
                let inner = lines[index]
                index += 1
                if depth == 1 { body.append(inner) }
                depth += inner.filter { $0 == "{" }.count - inner.filter { $0 == "}" }.count
            }
            guard !body.contains(where: { $0.contains("CodingKeys") || $0.contains("init(from decoder") }) else { continue }
            for member in body {
                let words = member.trimmingCharacters(in: .whitespaces).split(separator: " ")
                guard let at = words.firstIndex(where: { $0 == "let" || $0 == "var" }), at + 1 < words.count,
                    words[..<at].allSatisfy({ ["public", "private", "fileprivate", "internal"].contains($0) }),
                    words[at + 1].hasSuffix(":"), !member.contains("{")
                else { continue }
                names.append(String(words[at + 1].dropLast()))
            }
        }
        return names
    }

    /// The keys of every `enum CodingKeys` in Swift source: a case's raw value, else its name.
    static func codingKeys(in text: String) -> [String] {
        var keys: [String] = []
        var rest = Substring(text)
        while let start = rest.range(of: "enum CodingKeys: String, CodingKey {") {
            rest = rest[start.upperBound...]
            guard let end = rest.firstIndex(of: "}") else { break }
            let body = rest[..<end]
            rest = rest[end...]
            for line in body.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("case ") else { continue }
                for entry in trimmed.dropFirst(5).split(separator: ",") {
                    let parts = entry.split(separator: "=", maxSplits: 1)
                    if parts.count == 2 {
                        keys.append(parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
                    } else if let name = parts.first {
                        keys.append(name.trimmingCharacters(in: .whitespaces))
                    }
                }
            }
        }
        return keys
    }
}
