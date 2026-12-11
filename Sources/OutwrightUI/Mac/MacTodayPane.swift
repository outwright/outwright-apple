// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import SwiftUI

/// The Mac window's Today pane beside the mail: the month, and the agenda from today with a "+" for
/// a new event on each day. An event opens its details over the window; a day chosen in the month
/// takes the agenda there. It shows the calendars the Calendar section shows.
struct MacTodayPane: View {
    let app: AppModel
    let model: CalendarModel
    /// The calendars the Calendar section shows, which the pane follows.
    let shownCalendars: Set<String>?

    var body: some View {
        VStack(spacing: 0) {
            MiniMonth(model: model)
                .padding(.top, 6)
            Divider()
            AgendaView(app: app, model: model, adds: { app.showNewEvent(day: $0) }, stacksJoin: true)
        }
        .buttonStyle(.borderless)
        .background(Theme.background)
        .onChange(of: shownCalendars, initial: true) { _, shown in
            if model.shownCalendars != shown { model.shownCalendars = shown }
        }
        // Read as the Calendar section is.
        .modifier(MacCalendarReads(app: app, model: model))
        .accessibilityIdentifier("mac.todayPane")
    }
}

/// When a Mac calendar view reads its days again: once the engine answers, at each of its `calendar`
/// broadcasts, back at the front (a new day), and when the clock changes. Followed here, so none of
/// them draws the view's days again unless the read changes them.
struct MacCalendarReads: ViewModifier {
    let app: AppModel
    let model: CalendarModel
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: app.calendarReads, initial: true) { _, reads in
                if reads.ready { model.reload() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { model.sceneBecameActive() }
            }
            .onChange(of: app.clockChanges) { _, _ in model.reload() }
    }
}

/// The Today pane as a card under the toolbar, its leading edge dragged to change its width; dragged
/// well past its narrowest it closes and keeps the width it had for when it opens again.
struct MacTodayCard: View {
    let app: AppModel
    let model: CalendarModel
    let shownCalendars: Set<String>?
    @Binding var isShown: Bool
    @AppStorage(SettingsKeys.macTodayPaneWidth) private var width: Double = MacPaneBounds.today.standard

    var body: some View {
        MacTodayPane(app: app, model: model, shownCalendars: shownCalendars)
            .macPane(width: $width, bounds: .today, close: { isShown = false })
    }
}
#endif
