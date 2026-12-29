// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// What the modules said about removing an account, as its page shows it: the lines its
/// confirmation adds, and the first refusal, which stops the removal and offers a way out.
struct RemovalNotesShown {
    var lines: [String] = []
    var refusal: AccountRemovalRefusal?

    init() {}

    init(_ notes: [AccountRemovalNote]) {
        for note in notes {
            switch note {
            case .note(let line): lines.append(line)
            case .refused(let refused): if refusal == nil { refusal = refused }
            }
        }
    }
}

extension View {
    /// A refused removal: why, with the button to the page that puts it right, which opens as a sheet.
    func removalRefusal(_ refusal: Binding<AccountRemovalRefusal?>) -> some View {
        modifier(RemovalRefusalShown(refusal: refusal))
    }
}

private struct RemovalRefusalShown: ViewModifier {
    @Binding var refusal: AccountRemovalRefusal?
    @State private var choosing: AccountRemovalRefusal?

    func body(content: Content) -> some View {
        content
            .closesForQuit($refusal)
            .alert(
                Text(verbatim: refusal?.title ?? ""),
                isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } }),
                presenting: refusal
            ) { refused in
                Button {
                    choosing = refused
                    refusal = nil
                } label: {
                    Text(verbatim: refused.action)
                }
                Button(role: .cancel) { refusal = nil } label: { Text(ui: "Cancel") }
            } message: { refused in
                Text(verbatim: refused.message)
            }
            .closesForQuit($choosing)
            .sheet(item: $choosing) { refused in refused.choice().sheetSize(.form) }
    }
}
