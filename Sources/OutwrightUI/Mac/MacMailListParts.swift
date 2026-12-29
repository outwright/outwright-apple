// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import SwiftUI

/// Undo over the foot of the list, while a move or delete waits out its window, and the sending
/// toast above it while a message just sent goes out (with Undo while it is held).
struct MacUndoBar: View {
    let app: AppModel

    var body: some View {
        VStack(spacing: 8) {
            SendingToast(sending: app.sending) { Task { await app.undoSend() } }
            UndoToast(pending: app.pendingMail)
        }
        .padding(10)
        .animation(.snappy, value: app.pendingMail.current?.id)
        .animation(.snappy, value: app.sending)
    }
}
#endif
