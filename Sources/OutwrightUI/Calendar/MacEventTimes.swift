// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import SwiftUI

/// The Mac editor's date and times, as Outlook on the Mac has them: the day in a field with a month
/// to pick from, then the start "to" the end, each typed or chosen from a list. An all-day event, or
/// one that ends on another day, has its end's day too.
struct MacEventTimes: View {
    @Bindable var model: EventEditorModel

    var body: some View {
        LabeledContent {
            DayField(day: $model.startDay, zone: model.pickerZone, identifier: "editor.start")
        } label: {
            if model.isAllDay || endsOnAnotherDay { Text(ui: "Starts") } else { Text(ui: "Date") }
        }
        if model.isAllDay || endsOnAnotherDay {
            LabeledContent {
                DayField(day: $model.endDay, zone: model.pickerZone, identifier: "editor.end")
            } label: {
                Text(ui: "Ends")
            }
        }
        if !model.isAllDay {
            LabeledContent {
                HStack(spacing: 8) {
                    TimeField(
                        text: clock(model.start), choices: startChoices, label: "Start time",
                        identifier: "editor.startTime", pick: { model.startMinute = $0 },
                        type: { model.setStart(typed: $0) ? clock(model.start) : nil })
                    Text(ui: "to").foregroundStyle(Theme.secondaryText)
                    TimeField(
                        text: clock(model.end), choices: endChoices, label: "End time",
                        identifier: "editor.endTime", pick: { model.durationMinutes = $0 },
                        type: { model.setEnd(typed: $0) ? clock(model.end) : nil })
                }
            } label: {
                Text(ui: "Time")
            }
        }
    }

    private var endsOnAnotherDay: Bool { model.endDay != model.startDay }

    private var startChoices: [TimeField.Choice] {
        model.startMinuteChoices.map { minute in
            TimeField.Choice(value: minute, text: clock(model.startInstant(minute: minute)))
        }
    }

    /// "17:15 (30 min)".
    private var endChoices: [TimeField.Choice] {
        model.endLengthChoices.map { minutes in
            let time = clock(model.start.addingTimeInterval(Double(minutes) * 60))
            let length = model.durationText(minutes: minutes)
            return TimeField.Choice(value: minutes, text: minutes == 0 || length.isEmpty ? time : "\(time) (\(length))")
        }
    }

    private func clock(_ instant: Date) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = model.pickerZone
        style.locale = model.phone.locale ?? .current
        style.calendar = model.phone
        return instant.formatted(style)
    }
}

/// A day typed in a field, or picked from a month the calendar button opens.
private struct DayField: View {
    @Binding var day: Date
    let zone: TimeZone
    let identifier: String
    @State private var picksDay = false

    var body: some View {
        HStack(spacing: 4) {
            DatePicker(selection: $day, displayedComponents: .date) { EmptyView() }
                .datePickerStyle(.field)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier(identifier)
            Button {
                picksDay = true
            } label: {
                Image(systemName: Icons.calendar)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text(ui: "Choose the day"))
            .accessibilityIdentifier(identifier + ".month")
            .popover(isPresented: $picksDay, arrowEdge: .bottom) {
                DatePicker(
                    selection: Binding(get: { day }, set: { day = $0; picksDay = false }),
                    displayedComponents: .date
                ) { EmptyView() }
                .datePickerStyle(.graphical)
                .labelsHidden()
                .padding(8)
            }
        }
        .environment(\.timeZone, zone)
    }
}

/// A time typed in a field, or chosen from the list its arrow opens. A typed time that is no time
/// goes back to the time it had.
private struct TimeField: View {
    struct Choice: Hashable {
        let value: Int
        let text: String
    }

    let text: String
    let choices: [Choice]
    let label: LocalizedStringKey
    let identifier: String
    let pick: (Int) -> Void
    /// A typed time taken: the time it now says, nil when the text is no time.
    let type: (String) -> String?
    @State private var typing = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 0) {
            TextField(text: $typing) { Text(ui: label) }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
                .focused($focused)
                .onSubmit(commit)
                .accessibilityIdentifier(identifier)
            Menu {
                ForEach(choices, id: \.self) { choice in
                    Button(choice.text) { pick(choice.value) }
                }
            } label: {
                Image(systemName: Icons.unfolded)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(Text(ui: label))
            .accessibilityIdentifier(identifier + ".list")
        }
        .onAppear { typing = text }
        .onChange(of: text) { _, new in typing = new }
        .onChange(of: focused) { _, now in if !now { commit() } }
    }

    private func commit() {
        guard typing != text else { return }
        typing = type(typing) ?? text
    }
}
#endif
