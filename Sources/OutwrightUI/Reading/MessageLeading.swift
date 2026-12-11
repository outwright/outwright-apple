// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// What leads the reading view's top bar.
enum MessageLeading: Equatable {
    /// Beside the list: widen the conversation, or show the list again.
    case widen
    /// Pushed over the list (a phone): back to it.
    case back

    static func of(inPane: Bool) -> MessageLeading {
        inPane ? .widen : .back
    }
}

/// A held subject is cut to three lines on the Mac; the whole of it shows on hover. VoiceOver reads
/// the subject itself, whole, so it gets no hint of the same words.
struct WholeSubjectOnHover: ViewModifier {
    let subject: String
    let shown: Bool

    func body(content: Content) -> some View {
        if shown {
            content.help(subject).accessibilityHint(Text(verbatim: ""))
        } else {
            content
        }
    }
}
