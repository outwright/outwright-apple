// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient

/// What the Go engine takes and answers, as its contract golden keeps it
/// (`engine/compose/testdata/contract.golden.json`, joined by a fuller build's own golden where
/// one is in the checkout, `<folder>/engine/full/testdata/contract.golden.json`): the fakes are
/// held to it, so a command, a param or an answer's field the engine has not fails a test instead
/// of passing against a fake.
public struct EngineContract: Sendable {
    public struct Param: Sendable, Decodable {
        public var name: String
        public var kind: String
        public var required: Bool?
        public var choices: [String]?
    }

    public struct Command: Sendable, Decodable {
        public var name: String
        public var params: [Param]
    }

    private struct File: Decodable {
        var commands: [Command]
        var fields: [String]
    }

    /// Every command, by name.
    public private(set) var commands: [String: Command] = [:]
    /// Every field name an answer, an event or a broadcast of the engine's can carry.
    public private(set) var fields: Set<String> = []

    /// The contract of this checkout; nil where no golden is here (the engine not alongside).
    public static let current: EngineContract? = load(
        root: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent())

    /// The goldens under the repository at `root`: the open build's, and any fuller build's beside it.
    public static func load(root: URL) -> EngineContract? {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let paths = ["engine/compose/testdata/contract.golden.json"]
            + folders.sorted().map { "\($0)/engine/full/testdata/contract.golden.json" }
        var contract = EngineContract()
        var found = false
        for path in paths {
            guard let data = try? Data(contentsOf: root.appendingPathComponent(path)),
                let file = try? JSONDecoder().decode(File.self, from: data)
            else { continue }
            found = true
            for command in file.commands { contract.commands[command.name] = command }
            contract.fields.formUnion(file.fields)
        }
        return found ? contract : nil
    }

    /// The engine's own refusal of the request, as its registry resolves it: no such command
    /// (`unknown_command`), a param it takes none of, a required one missing, or a value its kind
    /// or choices do not admit (`resolve_failed`); nil for one the engine takes.
    public func refusal(of request: CommandRequest) -> JSONValue? {
        guard let command = commands[request.command] else {
            return ScriptedEngine.error("unknown_command", "the engine has no command \(request.command)")
        }
        for (name, value) in request.params {
            guard let param = command.params.first(where: { $0.name == name }) else {
                return ScriptedEngine.error("resolve_failed", "\(request.command) takes no param \(name)")
            }
            if let choices = param.choices, !choices.isEmpty, !value.isEmpty, !choices.contains(value) {
                return ScriptedEngine.error("resolve_failed", "\(request.command): \(name) is none of its choices")
            }
            switch param.kind {
            case "bool" where !["yes", "no"].contains(value),
                "int" where Int(value) == nil:
                return ScriptedEngine.error("resolve_failed", "\(request.command): \(name) is no \(param.kind)")
            default:
                break
            }
        }
        for param in command.params where param.required == true && request.params[param.name] == nil {
            return ScriptedEngine.error("resolve_failed", "\(request.command) needs param \(param.name)")
        }
        return nil
    }

    /// The catalog the engine answers `commands` with, as far as a client reads it: each command's
    /// name and params (`protocol.md`, Capability).
    public var catalog: JSONValue {
        let listed = commands.values.sorted { $0.name < $1.name }.map { command in
            JSONValue.object([
                "name": .string(command.name),
                "params": .array(command.params.map { param in
                    .object([
                        "name": .string(param.name), "kind": .string(param.kind),
                        "required": .bool(param.required ?? false)
                    ])
                })
            ])
        }
        return .object(["commands": .array(listed), "names": .array(commands.keys.sorted().map(JSONValue.string))])
    }

    /// The field names of `payload`, at any depth, the engine never answers with.
    public func strayFields(in payload: JSONValue) -> [String] {
        var stray: [String] = []
        func walk(_ value: JSONValue) {
            switch value {
            case .object(let members):
                for (key, member) in members {
                    if !fields.contains(key) { stray.append(key) }
                    walk(member)
                }
            case .array(let items):
                items.forEach(walk)
            default:
                break
            }
        }
        walk(payload)
        return stray.sorted()
    }
}
