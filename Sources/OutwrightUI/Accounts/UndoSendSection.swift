// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// Settings › Undo send, on the phone, the tablet and the Mac: the switch, and while it is on, how
/// long a sent message waits (`UndoSend`).
struct UndoSendSection: View {
    @AppStorage(SettingsKeys.undoSend) private var undoSend = true
    @AppStorage(SettingsKeys.undoSendDelay) private var delay = UndoSend.defaultDelay

    var body: some View {
        Section {
            Toggle(isOn: $undoSend) { Text(ui: "Undo send") }
                .accessibilityIdentifier("settings.undoSend")
            if undoSend {
                Picker(selection: $delay) {
                    ForEach(UndoSend.delays, id: \.self) { seconds in
                        Text(verbatim: String(format: L10n.string("%lld seconds"), Int64(seconds))).tag(seconds)
                    }
                } label: {
                    Text(ui: "Wait")
                }
                .accessibilityIdentifier("settings.undoSendDelay")
            }
        } footer: {
            Text(ui: "After you tap Send, your message waits a few seconds before it leaves, so you can take it back.")
        }
    }
}
