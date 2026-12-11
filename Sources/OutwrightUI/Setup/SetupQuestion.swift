// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import SwiftUI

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
        closesForQuit { model?.endQuestions() }.alert(
            Text(ui: "Different on this device"),
            isPresented: Binding(get: { model?.question != nil }, set: { _ in }),
            presenting: model?.question
        ) { question in
            Button { model?.answer(useOther: true) } label: {
                SetupQuestionText.text(question.use, otherwise: "Use it")
            }
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("setup.question.use")
            Button(role: .cancel) { model?.answer(useOther: false) } label: {
                SetupQuestionText.text(question.keep, otherwise: "Keep this one")
            }
            .accessibilityIdentifier("setup.question.keep")
        } message: { question in
            Text(verbatim: SetupTextCleaning.line(question.text.text(in: SetupQuestionText.language)))
        }
    }
}
