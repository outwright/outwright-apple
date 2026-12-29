// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The protocol version of the events this client reads (protocol.md, Event versioning).
public let engineProtocolVersion = 1

/// One event from the engine (protocol.md, Engine → client: events).
public struct EngineEvent: Sendable, Equatable, Decodable {
    public var protocolVersion: Int
    public var type: String
    public var jobID: String?
    public var note: String?
    public var code: String?
    public var message: String?
    public var answer: String?
    public var next: String?
    public var payload: JSONValue?

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol", type, jobID = "job_id", note, code, message = "msg", answer, next, payload
    }

    init(
        protocolVersion: Int, type: String, jobID: String? = nil, note: String? = nil, code: String? = nil,
        message: String? = nil, answer: String? = nil, next: String? = nil, payload: JSONValue? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.type = type
        self.jobID = jobID
        self.note = note
        self.code = code
        self.message = message
        self.answer = answer
        self.next = next
        self.payload = payload
    }

    /// Told on the broadcasts when a listener fell behind and lost some: what it shows may be
    /// out of step, and is read again. The client's own, never the engine's.
    public static let overflowed = EngineEvent(protocolVersion: 1, type: "ow_overflowed")

    /// Whether the event ends its command: a result or an error.
    public var isTerminal: Bool { type == "result" || type == "error" }

    /// The event types that belong to no command.
    public static let broadcastTypes: Set<String> = [
        "mail", "folders", "sync", "activity", "logs", "job", "calendar", "contacts", "attention",
        "blocked_senders", "push", "fault"
    ]
}

/// A command to run (protocol.md, Submitting a command).
public struct CommandRequest: Sendable, Equatable, Encodable {
    public var command: String
    public var params: [String: String]
    public var cursor: String?
    public var expectOwner: Bool

    public init(command: String, params: [String: String] = [:], cursor: String? = nil, expectOwner: Bool = false) {
        self.command = command
        self.params = params
        self.cursor = cursor
        self.expectOwner = expectOwner
    }

    enum CodingKeys: String, CodingKey {
        case command, params, cursor, expectOwner = "expect_owner"
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(command, forKey: .command)
        if !params.isEmpty { try container.encode(params, forKey: .params) }
        try container.encodeIfPresent(cursor, forKey: .cursor)
        if expectOwner { try container.encode(true, forKey: .expectOwner) }
    }
}

/// A question the engine puts to the client (protocol.md, The ask round-trip).
public struct EngineAsk: Sendable, Equatable, Decodable {
    public var id: String
    public var kind: String?
    public var text: String
    public var options: [String]?
    public var jobID: String?
    public var report: JSONValue?

    enum CodingKeys: String, CodingKey {
        case id, kind, text, options, jobID = "job_id", report
    }
}

/// The client's answer to a question.
public struct EngineAnswer: Sendable, Equatable, Encodable {
    public var text: String
    public var leaveOff: [String]

    public init(text: String, leaveOff: [String] = []) {
        self.text = text
        self.leaveOff = leaveOff
    }

    enum CodingKeys: String, CodingKey {
        case text, leaveOff = "leave_off"
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        if !leaveOff.isEmpty { try container.encode(leaveOff, forKey: .leaveOff) }
    }
}

/// One page of a command's answer: its value and the cursor of the next page, nil at the end.
public struct Page<Value: Sendable>: Sendable {
    public var value: Value
    public var next: String?
    public var answer: String?
}

/// What the engine said about itself at the handshake.
public struct Handshake: Sendable, Equatable {
    /// `open` or `full`.
    public var plan: String
    public var version: String
    /// Whether the daemon takes this connection for the owner's (a verified Outwright app's, or the
    /// owner's own), so the gate never stops it; one that does not say is taken to.
    public var owner = true
}

/// The choice the gate would have asked about, on the owner's own connection (`owner_choice`):
/// the question, and its report for the screen's own choice.
public struct OwnerChoice: Sendable, Equatable {
    public var text: String
    public var report: JSONValue?

    public init(text: String, report: JSONValue?) {
        self.text = text
        self.report = report
    }
}

/// Why a call to the engine did not answer.
public enum ClientError: Error, Sendable, Equatable {
    /// The engine answered with an error event: its code (protocol.md, Error codes), its words for a
    /// person and its payload.
    case engine(code: String, message: String, payload: JSONValue?)
    /// The connection to the engine ended.
    case closed
    /// What the engine sent did not read.
    case malformed
    /// The engine speaks a newer protocol than this client.
    case protocolTooNew

    /// The owner's choice an `owner_choice` error carries, nil for any other error.
    public var ownerChoice: OwnerChoice? {
        guard case let .engine(code, message, payload) = self, code == "owner_choice" else { return nil }
        return OwnerChoice(text: message, report: payload)
    }
}

/// A terminal event read as its head and its payload as the call's type, in one read.
struct TypedEnd<R: Decodable>: Decodable {
    var head: EngineEvent
    var payload: R?

    private enum Key: String, CodingKey { case payload }

    init(from decoder: any Decoder) throws {
        head = try EventHead(from: decoder).event
        payload = try decoder.container(keyedBy: Key.self).decodeIfPresent(R.self, forKey: .payload)
    }
}

/// A typed call's result payload, as it is handed from the read loop to the call.
struct TypedPayload<R: Sendable>: Sendable {
    var payload: R?
}

/// An event read without its payload: what says where it goes.
struct EventHead: Decodable {
    var event: EngineEvent

    private enum Key: String, CodingKey {
        case protocolVersion = "protocol", type, jobID = "job_id", note, code, message = "msg", answer, next
    }

    init(from decoder: any Decoder) throws {
        let head = try decoder.container(keyedBy: Key.self)
        event = EngineEvent(
            protocolVersion: try head.decode(Int.self, forKey: .protocolVersion),
            type: try head.decode(String.self, forKey: .type),
            jobID: try head.decodeIfPresent(String.self, forKey: .jobID),
            note: try head.decodeIfPresent(String.self, forKey: .note),
            code: try head.decodeIfPresent(String.self, forKey: .code),
            message: try head.decodeIfPresent(String.self, forKey: .message),
            answer: try head.decodeIfPresent(String.self, forKey: .answer),
            next: try head.decodeIfPresent(String.self, forKey: .next))
    }
}

extension ClientError {
    /// A command the engine said nothing on for the client's limit (`EngineClient.defaultAnswerLimit`):
    /// the call ends so no screen waits for ever, and the engine is told to stop the command.
    public static let notAnswered = ClientError.engine(code: "not_answered", message: "", payload: nil)
}
