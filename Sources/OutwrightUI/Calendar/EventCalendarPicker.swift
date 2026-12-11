// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// The calendar the event goes to, with its account; a menu of the writable ones for a new event.
struct EventCalendarPicker: View {
    let model: EventEditorModel

    var body: some View {
        if let chosen = model.chosen {
            if model.isNew && model.writableCalendars.flatMap(\.calendars).count > 1 {
                Menu {
                    ForEach(model.writableCalendars, id: \.account.id) { group in
                        Section(group.account.accountName.isEmpty ? group.account.email : group.account.accountName) {
                            ForEach(group.calendars) { cal in
                                Button { model.calendar = cal.id } label: {
                                    if cal.id == model.calendar {
                                        Label(cal.name, systemImage: Icons.confirm)
                                    } else {
                                        Text(verbatim: cal.name)
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    calendarLabel(chosen.account, chosen.calendar, chevron: true)
                }
                .accessibilityLabel(Text(ui: "Calendar"))
                .accessibilityIdentifier("editor.calendar")
            } else {
                calendarLabel(chosen.account, chosen.calendar, chevron: false)
            }
        }
    }

    private func calendarLabel(_ account: ComposeAccount, _ cal: CalendarRow, chevron: Bool) -> some View {
        HStack(spacing: 8) {
            Avatar(account, size: 24)
            Text(verbatim: cal.name).font(.headline).lineLimit(1).foregroundStyle(.primary)
            if chevron { Image(systemName: Icons.unfolded).font(.footnote).foregroundStyle(Theme.secondaryText) }
        }
    }
}
