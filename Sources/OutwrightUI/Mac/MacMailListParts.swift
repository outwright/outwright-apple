// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import SwiftUI

/// Undo over the foot of the list, while a move or delete waits out its window.
struct MacUndoBar: View {
    let pending: PendingMail

    var body: some View {
        UndoToast(pending: pending)
            .padding(10)
            .animation(.snappy, value: pending.current?.id)
    }
}
#endif
