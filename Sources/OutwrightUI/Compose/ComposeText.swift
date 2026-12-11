// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// The message's text on the compose screen: the web editor, which takes the keyboard from the
/// fields when it is touched.
struct ComposeText: View {
    let model: ComposeModel
    let focus: FocusState<ComposeView.Field?>.Binding
    /// The editor can't be shown.
    let onUnavailable: @MainActor () -> Void
    /// A touch let go of a field's focus: the text takes the keyboard once it has gone.
    @State private var takesFocus = false

    var body: some View {
        WebEditor(
            html: model.editorHTML, allowRemote: model.remotePictures, pictures: model.inlinePictures,
            events: model, attach: { model.attachEditor($0) }, onUnavailable: onUnavailable,
            onTouch: touched)
        .onChange(of: focus.wrappedValue) { _, field in
            guard field == nil, takesFocus else { return }
            takesFocus = false
            // After the update that let the field go, which takes the keyboard from whatever holds it.
            Task { model.focusBody() }
        }
    }

    /// A touch in the text takes the keyboard from a field. SwiftUI doesn't see the web view take it
    /// and gives it back to the field it had; so the field's focus is let go as the finger comes down,
    /// and once it has gone the text takes the keyboard, the caret where the tap put it.
    private func touched() {
        guard focus.wrappedValue != nil else { return }
        takesFocus = true
        focus.wrappedValue = nil
    }
}
