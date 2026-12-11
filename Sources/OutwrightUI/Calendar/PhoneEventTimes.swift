// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// The phone editor's start and end, each a date and time picker, then the length.
struct PhoneEventTimes: View {
    @Bindable var model: EventEditorModel

    var body: some View {
        Group {
            DatePicker(selection: $model.start, displayedComponents: components) { Text(ui: "Starts") }
                .accessibilityIdentifier("editor.start")
            DatePicker(selection: $model.end, displayedComponents: components) { Text(ui: "Ends") }
                .accessibilityIdentifier("editor.end")
        }
        .environment(\.timeZone, model.pickerZone)
        if model.isAllDay {
            LabeledContent {
                Text(verbatim: model.durationText)
            } label: {
                Text(ui: "Length")
            }
        } else {
            lengthPicker
        }
    }

    private var components: DatePickerComponents {
        model.isAllDay ? [.date] : [.date, .hourAndMinute]
    }

    /// A timed event's length: choosing one moves the end.
    private var lengthPicker: some View {
        let current = model.durationMinutes
        let choices = EventEditorModel.durations.contains(current)
            ? EventEditorModel.durations : (EventEditorModel.durations + [current]).sorted()
        return Picker(selection: $model.durationMinutes) {
            ForEach(choices, id: \.self) { minutes in
                Text(verbatim: model.durationText(minutes: minutes)).tag(minutes)
            }
        } label: {
            Text(ui: "Length")
        }
        .accessibilityIdentifier("editor.length")
    }
}
