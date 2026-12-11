// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

extension EngineClient {
    /// The settings control (protocol.md, Settings control): `get` answers the snapshot, `set` and
    /// `reset` the resulting value.
    public func settings(_ operation: String, key: String = "", value: JSONValue? = nil) async throws(ClientError)
        -> JSONValue {
        // An engine that stopped answers no settings request either: the same limit as a command's.
        let limit = answerLimit
        let session = try await request(
            "session/new", .object(["cwd": .string("/"), "mcpServers": .array([])]), limit: limit)
        guard let id = session["sessionId"]?.string else { throw .malformed }
        open(session: id, typed: nil, progress: nil, ask: nil)
        defer { close(session: id) }
        var settings: [String: JSONValue] = ["operation": .string(operation)]
        if !key.isEmpty { settings["key"] = .string(key) }
        if let value { settings["value"] = value }
        guard let text = JSONValue.object(["control": .string("settings"), "settings": .object(settings)]).data(),
            let prompt = String(data: text, encoding: .utf8)
        else { throw .malformed }
        let result = try await request(
            "session/prompt",
            .object([
                "sessionId": .string(id),
                "prompt": .array([.object(["type": .string("text"), "text": .string(prompt)])])
            ])
        ) { promptID in
            self.watchdogs[id] = Task { await self.watch(session: id, prompt: promptID, limit: limit) }
        }
        return result["_meta"]?["ow_settings"] ?? .null
    }
}
