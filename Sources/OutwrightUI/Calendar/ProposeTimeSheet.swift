// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Propose a new time: the new start and end (from the meeting's own), the answer that goes with it,
/// Tentative or Decline, and a note to the organiser. Send hands it on; the engine asks the owner
/// before anything is sent.
struct ProposeTimeSheet: View {
    @State var model: ProposeTimeModel
    /// The phone's calendar, the times picked in its zone.
    let phone: Calendar
    let send: (ProposeTimeModel) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Group {
                        DatePicker(selection: $model.start, displayedComponents: components) { Text(ui: "Starts") }
                            .accessibilityIdentifier("propose.start")
                        DatePicker(selection: $model.end, displayedComponents: components) { Text(ui: "Ends") }
                            .accessibilityIdentifier("propose.end")
                    }
                    .environment(\.calendar, phone)
                    .environment(\.timeZone, phone.timeZone)
                } footer: {
                    if !model.canSend {
                        Text(ui: "The new time ends before it starts.").foregroundStyle(Theme.delete)
                    }
                }
                Section {
                    Picker(selection: $model.answer) {
                        Text(ui: "Tentative").tag(InvitationAnswer.tentative)
                        Text(ui: "Decline").tag(InvitationAnswer.decline)
                    } label: {
                        Text(ui: "Your answer")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityIdentifier("propose.answer")
                } header: {
                    Text(ui: "Your answer")
                }
                Section {
                    TextField(text: $model.note, axis: .vertical) { Text(ui: "Add a note…") }
                        .lineLimit(1...6)
                        .accessibilityIdentifier("propose.note")
                }
            }
            .navigationTitle(Text(ui: "Propose a new time"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text(ui: "Cancel") }
                        .accessibilityIdentifier("propose.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        send(model)
                        dismiss()
                    } label: {
                        Text(ui: "Send")
                    }
                    .disabled(!model.canSend)
                    .accessibilityIdentifier("propose.send")
                }
            }
        }
    }

    private var components: DatePickerComponents {
        model.allDay ? [.date] : [.date, .hourAndMinute]
    }
}
