// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import Observation
public import OutwrightClient

/// The daemon's `confirm`s on the Mac: an agent's send, delete or account change the owner is asked
/// about in the app (protocol.md, The ask round-trip). One is shown at a time, the rest wait in
/// turn; OK allows it (an agent's send or delete may also be allowed for a while or always), and
/// Cancel, a closed window, a Quit or no answer is a no.
@MainActor @Observable
public final class OwnerConfirms {
    /// An answer the owner can give, as the daemon names it.
    public enum Choice: String, Sendable, CaseIterable {
        case allow = "ok"
        case allowForAWhile = "ok_for_a_while"
        case alwaysAllow = "always"
        case deny = "cancel"
    }

    /// One confirm as it is shown.
    public struct Question: Identifiable, Equatable, Sendable {
        public var id: String
        public var text: String
        public var report: [String]
        /// The answers it offers, in the daemon's order; always Allow and Deny.
        public var choices: [Choice] = [.allow, .deny]
    }

    /// The confirm shown, nil while none waits.
    public private(set) var current: Question?
    /// The confirms waiting behind it, oldest first, each with where its answer goes and the ask it
    /// came from (`token`, so a withdrawn one is found whatever its id says).
    @ObservationIgnored private var queue: [Waiting] = []
    private struct Waiting {
        let question: Question
        let answer: CheckedContinuation<Choice, Never>
        let token: UUID
    }
    /// Where the shown confirm's answer goes.
    @ObservationIgnored private var shownAnswer: CheckedContinuation<Choice, Never>?
    /// The ask the shown confirm came from.
    @ObservationIgnored private var shownToken: UUID?
    /// The app is quitting: no confirm is shown any more, each is a no.
    @ObservationIgnored private var hasQuit = false

    /// Called each time a confirm comes to be shown: the Mac opens its window and comes to the front.
    @ObservationIgnored public var onShow: (@MainActor () -> Void)?

    /// What a report shows at most, as the daemon's own alert does.
    static let maxLines = 20
    static let maxLine = 200

    /// What a report shows at most: the daemon's alert's bounds, or less where a test sets it.
    @ObservationIgnored private let maxLines: Int
    @ObservationIgnored private let maxLine: Int

    public convenience init() { self.init(maxLines: OwnerConfirms.maxLines, maxLine: OwnerConfirms.maxLine) }

    init(maxLines: Int, maxLine: Int) {
        self.maxLines = maxLines
        self.maxLine = maxLine
    }

    /// How many confirms wait behind the one shown.
    var waiting: Int { queue.count }

    /// The answer to a question the daemon puts outside a job: a confirm is shown and answered; any
    /// other is not this one's, and nil leaves it to whoever else the daemon asks.
    public func ask(_ ask: EngineAsk) async -> EngineAnswer? {
        guard ask.kind == "confirm" else { return nil }
        let question = Question(
            id: ask.id, text: SetupTextCleaning.line(ask.text),
            report: Self.lines(ask.report, maxLines: maxLines, maxLine: maxLine), choices: Self.choices(ask.options))
        let chosen: Choice
        if hasQuit || Task.isCancelled {
            chosen = .deny
        } else {
            // The daemon withdrawing the question (its ask cancelled: another client answered, it
            // timed out, the engine is gone) takes it down.
            let token = UUID()
            chosen = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if current == nil {
                        current = question
                        shownAnswer = continuation
                        shownToken = token
                        onShow?()
                    } else {
                        queue.append(Waiting(question: question, answer: continuation, token: token))
                    }
                }
            } onCancel: {
                Task { @MainActor in self.withdraw(token) }
            }
        }
        return EngineAnswer(text: chosen.rawValue)
    }

    /// The daemon withdrew the ask `token`: a no, taken down when shown (the next one waiting is
    /// shown) and dropped when waiting; nothing when it was answered already.
    private func withdraw(_ token: UUID) {
        if shownToken == token {
            answer(.deny)
        } else if let index = queue.firstIndex(where: { $0.token == token }) {
            let entry = queue.remove(at: index)
            entry.answer.resume(returning: .deny)
        }
    }

    /// The answers an ask offers: Allow and Deny always, and those of its options the app knows,
    /// in the order Choice lists them.
    static func choices(_ options: [String]?) -> [Choice] {
        let offered = Set(options ?? []).union([Choice.allow.rawValue, Choice.deny.rawValue])
        return Choice.allCases.filter { offered.contains($0.rawValue) }
    }

    /// The owner's yes or no to the confirm shown; the next one waiting is shown.
    public func answer(allow: Bool) {
        answer(allow ? .allow : .deny)
    }

    /// The owner's answer to the confirm shown, a no when it did not offer it; the next one waiting
    /// is shown.
    public func answer(_ choice: Choice) {
        guard let answer = shownAnswer else { return }
        let offered = current?.choices.contains(choice) ?? false
        shownAnswer = nil
        shownToken = nil
        current = nil
        answer.resume(returning: offered ? choice : .deny)
        guard !queue.isEmpty else { return }
        let next = queue.removeFirst()
        current = next.question
        shownAnswer = next.answer
        shownToken = next.token
        onShow?()
    }

    /// The window showing confirm `id` was closed: a no, unless it was answered already (the window
    /// closes once none is left).
    public func windowClosed(_ id: String) {
        guard current?.id == id else { return }
        answer(allow: false)
    }

    /// The app quits: every confirm is a no, and so is every one after.
    public func quitting() {
        hasQuit = true
        let waiting = queue
        queue = []
        answer(allow: false)
        for entry in waiting { entry.answer.resume(returning: .deny) }
    }

    /// A Quit that did not happen: confirms are shown again.
    public func quitAbandoned() {
        hasQuit = false
    }

    /// The report as lines: one "key: value" per field in key order, a list joined by commas, each
    /// one line with nothing that could forge another, capped as the daemon's alert is.
    static func lines(
        _ report: JSONValue?, maxLines: Int = OwnerConfirms.maxLines, maxLine: Int = OwnerConfirms.maxLine
    ) -> [String] {
        guard case let .object(fields) = report else { return [] }
        let keys = fields.keys.sorted()
        var out: [String] = []
        for (index, key) in keys.enumerated() {
            if index == maxLines {
                out.append("… \(keys.count - index)")
                break
            }
            let line = SetupTextCleaning.line(key + ": " + value(fields[key] ?? .null))
            out.append(String(line.prefix(maxLine)))
        }
        return out
    }

    private static func value(_ value: JSONValue) -> String {
        switch value {
        case let .string(text): text
        case let .array(items): items.map { Self.value($0) }.joined(separator: ", ")
        case let .bool(flag): flag ? "true" : "false"
        case let .number(number): number.formatted()
        case .null: ""
        case .object: (try? JSONEncoder().encode(value)).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
        }
    }
}
