// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import OutwrightClient
import SwiftUI

/// The calendar in the Mac window's content column: the month's name over the day, the week or the
/// month the toolbar chose, the calendars ticked in the sidebar. An event clicked shows its details
/// in the detail pane; a slot clicked in the hours, or a day double-clicked in the month, opens the
/// quick event there.
struct MacCalendarColumn: View {
    let app: AppModel
    @Bindable var model: CalendarModel
    @State private var cannotAdd = false
    @State private var isAddingSubscription = false

    var body: some View {
        VStack(spacing: 0) {
            AttentionBanners(app: app)
            if model.failed {
                ProblemBanner(text: L10n.string("The calendar couldn't be read. Try again."))
            }
            if app.hasNoAccount {
                NoAccountView(app: app, icon: Icons.calendar, message: "Add an account to see your calendar.")
                    .frame(maxHeight: .infinity)
            } else if model.saysNoCalendars {
                noCalendars.frame(maxHeight: .infinity)
            } else {
                Text(verbatim: model.monthTitle)
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .accessibilityAddTraits(.isHeader)
                Divider()
                content.frame(maxHeight: .infinity)
            }
        }
        .background(Theme.background)
        // The engine answering, its accounts and each `calendar` broadcast: what the engine has shows.
        .modifier(MacCalendarReads(app: app, model: model))
        .task { await model.observeSettings() }
        .onAppear { MacCalendarViews.prepare(model) }
        // The hours show the time it is once the window has laid them out (the grid's own scroll at
        // its appearing comes before the split view has given it its height).
        .task {
            try? await Task.sleep(for: .milliseconds(200))
            if model.isToday(model.anchorDay) { model.nowScrolls &+= 1 }
        }
        .closesForQuit($cannotAdd)
        .alert(Text(ui: "No calendar takes new events"), isPresented: $cannotAdd) {
            Button(role: .cancel) {} label: { Text(ui: "OK") }
        } message: {
            Text(ui: "Add an account with a calendar to add events. Subscribed calendars can't be changed.")
        }
        .sheet(
            isPresented: $isAddingSubscription, onDismiss: { app.openPending() },
            content: {
                SubscriptionAddView(model: SubscriptionAddModel(app: app)) { model.added($0) }.sheetSize(.form)
            })
        .closesForQuit($isAddingSubscription)
        .closesForEvents(isOpen: isAddingSubscription) { isAddingSubscription = false }
    }

    @ViewBuilder private var content: some View {
        switch model.mode {
        case .month: MacMonthGrid(app: app, model: model, addEvent: addEvent)
        case .agenda: AgendaView(app: app, model: model)
        case .day, .threeDay, .week, .workWeek: DayGridView(app: app, model: model, addEvent: addEvent)
        }
    }

    /// An account, but no calendar to show: where one comes from.
    private var noCalendars: some View {
        ContentUnavailableView {
            Label { Text(ui: "No calendars") } icon: { Image(systemName: Icons.calendar) }
        } description: {
            Text(ui: "Add an account that has a calendar, or subscribe to a published one.")
        } actions: {
            Button { app.isAddingAccount = true } label: { Text(ui: "Add account") }
            Button { isAddingSubscription = true } label: { Text(ui: "Add subscribed calendar") }
        }
    }

    /// A slot in the hour grid: the quick event at its time, or why there can't be one.
    private func addEvent(at start: Date) {
        if model.refusesNewEvents { cannotAdd = true } else { app.showQuickEvent(start: start) }
    }
}
#endif

#if os(macOS)
/// The month as the Mac shows it: a cell per day of its weeks, each with its events' titles in their
/// calendars' colours, as many as fit and a count of the rest. An event clicked shows its details; a
/// day double-clicked opens the quick event on it.
struct MacMonthGrid: View {
    let app: AppModel
    let model: CalendarModel
    let addEvent: (Date) -> Void
    /// The most events a cell lists before it counts the rest.
    private static let shown = 3

    var body: some View {
        let weeks = stride(from: 0, to: model.days.count, by: 7).map {
            Array(model.days[$0..<min($0 + 7, model.days.count)])
        }
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(model.weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(verbatim: symbol).font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 4)
            Divider()
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                HStack(spacing: 0) {
                    ForEach(week) { day in
                        cell(day)
                        Divider()
                    }
                }
                Divider()
            }
        }
    }

    private func cell(_ day: DayColumn) -> some View {
        let events = day.allDay + day.timed.map(\.event)
        let inMonth = model.calendar.isDate(day.day, equalTo: model.anchorDay, toGranularity: .month)
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: day.day.formatted(.dateTime.day()))
                .font(.callout.weight(model.isToday(day.day) ? .bold : .regular))
                .foregroundStyle(model.isToday(day.day) ? Theme.accent : inMonth ? .primary : .secondary)
            ForEach(events.prefix(Self.shown), id: \.occurrenceKey) { event in
                Button { app.eventToShow = event.request } label: {
                    HStack(spacing: 4) {
                        Circle().fill(Color(calendar: model.color(of: event.calendar))).frame(width: 6, height: 6)
                        Text(verbatim: event.title).font(.caption).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text(verbatim: event.title))
            }
            if events.count > Self.shown {
                Text(ui: "\(events.count - Self.shown) more").font(.caption2).foregroundStyle(.secondary)
            }
            if let quick = app.quickEvent, model.calendar.isDate(quick.start, inSameDayAs: day.day) {
                QuickEventPlaceholder(app: app, request: quick).frame(height: 18)
            }
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { addEvent(model.slot(on: day.day, minute: 9 * 60)) }
        .accessibilityElement(children: .contain)
    }
}
#endif
