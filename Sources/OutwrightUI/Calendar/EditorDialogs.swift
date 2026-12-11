// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// Discard your changes, and the warning before a series' exceptions go.
struct EditorDialogs: ViewModifier {
    let model: EventEditorModel
    @Binding var asksToDiscard: Bool
    @Binding var warnsOverrides: Bool
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            // Swiping the sheet away would lose what is typed without asking.
            .interactiveDismissDisabled(model.hasChanges)
            .closesForQuit($asksToDiscard)
            .confirmationDialog(
                Text(ui: "Discard your changes?"), isPresented: $asksToDiscard, titleVisibility: .visible
            ) {
                Button(role: .destructive) { dismiss() } label: { Text(ui: "Discard changes") }
                Button(role: .cancel) {} label: { Text(ui: "Keep editing") }
            }
            .closesForQuit($warnsOverrides)
            .confirmationDialog(
                Text(ui: "Save the change to the whole series?"), isPresented: $warnsOverrides,
                titleVisibility: .visible
            ) {
                Button(role: .destructive) { save() } label: { Text(ui: "Save the series") }
                    .accessibilityIdentifier("editor.saveSeries")
                Button(role: .cancel) {} label: { Text(ui: "Keep editing") }
            } message: {
                Text(
                    ui: """
                        A new time or repeat for the series removes what was changed or deleted in single events \
                        of it.
                        """)
            }
    }
}
