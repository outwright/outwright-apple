// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import Observation
public import OutwrightClient
public import SwiftUI

/// One difference at a time, after the button: what differs, for which account, and whether this
/// device takes the other side's, in the engine's words in the interface's language. No secret is
/// ever shown, only that one differs.
enum SetupQuestionText {
    /// The language the interface shows, as the engine's wording names it.
    static var language: String {
        Bundle.module.preferredLocalizations.first?.hasPrefix("sv") == true ? "sv" : "en"
    }

    /// One of the question's texts in the interface's language, cleaned of what could forge a line;
    /// the screen's own word when the engine gave none.
    static func text(_ wording: SetupWording, otherwise fallback: String) -> Text {
        let shown = SetupTextCleaning.line(wording.text(in: language))
        return shown.isEmpty ? Text(verbatim: L10n.string(fallback)) : Text(verbatim: shown)
    }
}

/// Text a setup carries, shown as one line: controls, line and paragraph separators, direction
/// marks and overrides removed, and a long one cut (protocol.md, The ask round-trip).
enum SetupTextCleaning {
    static let longest = 500

    static func line(_ text: String) -> String {
        let removed: Set<Unicode.Scalar> = [
            "\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}", "\u{2066}", "\u{2067}",
            "\u{2068}", "\u{2069}", "\u{2028}", "\u{2029}"
        ]
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars.prefix(longest * 4) {
            if removed.contains(scalar) { continue }
            if scalar.properties.generalCategory == .control {
                kept.append(" ")
            } else {
                kept.append(scalar)
            }
        }
        return String(String(kept).prefix(longest))
    }
}

extension View {
    /// Shows the model's question, while there is one, as an alert; Quit on the Mac ends it unanswered,
    /// so nothing is added.
    func setupQuestion(_ model: SetupModel?) -> some View {
        setupQuestionAlert(
            model?.question, answer: { model?.answer(useOther: $0) }, end: { model?.endQuestions() })
    }

    /// Shows the question waiting in `questions` as an alert, as a setup's import does.
    public func setupQuestions(_ questions: SetupQuestions) -> some View {
        setupQuestionAlert(questions.question, answer: { questions.answer(useOther: $0) }, end: { questions.end() })
    }

    private func setupQuestionAlert(
        _ question: SetupQuestion?, answer: @escaping @MainActor (Bool) -> Void, end: @escaping @MainActor () -> Void
    ) -> some View {
        closesForQuit { end() }.alert(
            Text(ui: "Different on this device"),
            isPresented: Binding(get: { question != nil }, set: { _ in }),
            presenting: question
        ) { question in
            Button { answer(true) } label: {
                SetupQuestionText.text(question.use, otherwise: "Use it")
            }
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("setup.question.use")
            Button(role: .cancel) { answer(false) } label: {
                SetupQuestionText.text(question.keep, otherwise: "Keep this one")
            }
            .accessibilityIdentifier("setup.question.keep")
        } message: { question in
            Text(verbatim: SetupTextCleaning.line(question.text.text(in: SetupQuestionText.language)))
        }
    }
}

/// A module's setup questions, one at a time, put to the owner as a setup's import puts them
/// (`.setupQuestions(_:)`): `ask` waits for the owner's answer to the difference shown. A question of
/// another kind, or one while another waits, is answered cancel.
@MainActor @Observable public final class SetupQuestions {
    public private(set) var question: SetupQuestion?
    @ObservationIgnored private var answering: CheckedContinuation<SetupAnswer, Never>?

    public init() {}

    public func ask(_ asked: SetupQuestion) async -> SetupAnswer {
        switch asked.kind {
        case .list, .send: return .cancel
        default: break
        }
        guard answering == nil else { return .cancel }
        question = asked
        return await withCheckedContinuation { answering = $0 }
    }

    /// Take the other side's, or keep this device's.
    public func answer(useOther: Bool) {
        guard let answering else { return }
        self.answering = nil
        question = nil
        answering.resume(returning: useOther ? .use : .keep)
    }

    /// Ends the question unanswered: the command is told to stop.
    public func end() {
        question = nil
        let waiting = answering
        answering = nil
        waiting?.resume(returning: .cancel)
    }
}
