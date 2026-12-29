// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// A fault on our side, not the owner's or their mail server's: a registration, a service or a build
/// setting of ours that is wrong, or a fault in the app. `kind` names it, stable and short (such as
/// `account.discovery`); `detail` is its facts, as the system or a service gave them, never the
/// owner's mail, addresses or secrets.
public struct Fault: Sendable, Equatable {
    public let kind: String
    public let detail: String

    public init(kind: String, detail: String) {
        self.kind = kind
        self.detail = detail
    }
}

/// Where a fault goes to be reported to us: the full build's support (with the app's report), none
/// in the open build.
@MainActor public protocol FaultSending: AnyObject {
    /// Sends `fault`; whether it goes to us (false: it can't, as this launch has sent its share).
    @discardableResult func send(_ fault: Fault) -> Bool
    /// Whether a fault of `kind` goes (or went) to us this launch, without sending anything: what a
    /// screen may say.
    func goes(_ kind: String) async -> Bool
}

/// The app's one place to report a fault on our side, which any module may be handed: it passes each
/// fault to the build's sender, and does nothing while there is none (the open build). A fault is
/// reported without asking the owner: it is what the app needs to work. Its text holds nothing of
/// theirs; the full build's sender adds the app's report (its logs), scrubbed of the accounts'
/// identifiers, so we see what led up to it.
@MainActor public final class Faults {
    /// Where the faults go; nil: nowhere. Where the build gives one later (`senderComing`), faults
    /// reported before it is set (while the build's composition is made) are held, a few, and go
    /// when it comes.
    public var sender: (any FaultSending)? {
        didSet {
            // Screens waiting to be told are answered now, whether a sender came or not.
            defer {
                let asking = self.asking
                self.asking = []
                for screen in asking { screen.resume() }
            }
            guard let sender else { return }
            let held = self.held
            self.held = []
            for fault in held { sender.send(fault) }
        }
    }
    /// The most faults held while there is no sender.
    static let heldLimit = 8
    private var held: [Fault] = []
    private var asking: [CheckedContinuation<Void, Never>] = []
    /// Whether the build sets a sender after this is made; without one coming, nothing is held and
    /// nothing counts as going.
    private let senderComing: Bool

    public init(sender: (any FaultSending)? = nil, senderComing: Bool = false) {
        self.senderComing = senderComing
        self.sender = sender
    }

    /// Reports `fault`; whether it goes to us, so the owner is told so only when it does. A fault
    /// held for the sender that is coming goes with it, and counts as going.
    @discardableResult public func report(_ fault: Fault) -> Bool {
        guard let sender else {
            guard senderComing else { return false }
            if held.contains(fault) { return true }
            guard held.count < Self.heldLimit else { return false }
            held.append(fault)
            return true
        }
        return sender.send(fault)
    }

    /// Whether a fault of `kind` goes (or went) to us this launch, asked without reporting one, so a
    /// screen words its message ("We've been told") only when it is true: it waits for the sender
    /// that is coming, and for the sender's own answer.
    public func goes(_ kind: String) async -> Bool {
        if sender == nil {
            guard senderComing, held.contains(where: { $0.kind == kind }) else { return false }
            await withCheckedContinuation { asking.append($0) }
        }
        return await sender?.goes(kind) ?? false
    }
}

extension Faults {
    /// The kind of fault the engine reports for a push code that is our fault (the relay refusing the
    /// app, the relay failing, the provider refusing our request); nil for any other code.
    public static func pushKind(code: String?) -> String? {
        switch code {
        case "push_relay_refused": "push.relay.refused"
        case "push_relay_failed": "push.relay.server"
        case "push_provider_refused": "graph.request"
        default: nil
        }
    }
}
