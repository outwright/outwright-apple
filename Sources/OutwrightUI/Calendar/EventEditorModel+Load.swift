// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// What the editor opens with, from the engine.
extension EventEditorModel {
    /// Reads the event to edit, the calendars it can go in and the people the owner knows.
    func load() async {
        let read = await app.onEngine { client throws(ClientError) in try await client.calendars() }
        let rows = read ?? []
        // A new event with no calendars read has nowhere to go: said at once, not at Save.
        if read == nil, editing == nil { loadFailed = true }
        let chosen = CalendarColors.chosen(.standard)
        writableCalendars = app.composeAccounts.compactMap { account in
            let calendars = rows.filter { !$0.readOnly && !$0.subscribed && $0.account == account.id }
                .map { CalendarColors.applied($0, chosen) }
            return calendars.isEmpty ? nil : (account: account, calendars: calendars)
        }
        calendarAccounts = Dictionary(rows.compactMap { row in row.account.map { (row.id, $0) } },
            uniquingKeysWith: { first, _ in first })
        if let editing {
            let whole = scope == .event
            guard let edit = await app.onEngine({ client throws(ClientError) in
                try await client.editing(editing.event, occurrence: editing.occurrence, wholeSeries: whole)
            }) else {
                loadFailed = true
                loaded = true
                return
            }
            open(edit, id: editing.event)
        } else {
            let all = writableCalendars.flatMap(\.calendars)
            let preferred = rows.first(where: \.isDefault)?.id
            // The account in view's own calendar: the default one when it is the account's, else its first.
            let inView = writableCalendars.first { $0.account.id == app.engineAccountInView?.id }?.calendars ?? []
            // A calendar chosen while this read is kept.
            calendar = calendar ?? inView.first { $0.id == preferred }?.id ?? inView.first?.id
                ?? all.first { $0.id == preferred }?.id ?? all.first?.id
        }
        // Given up on (the quick event went to the full editor), it is read again there.
        guard !Task.isCancelled else { return }
        loaded = true
        readKnown()
        await knownRead?.value
        await checkRule()
    }

    /// Reads the people the owner knows as the account of the calendar chosen (as every account
    /// that is on while it has none), for the guests' suggestions: never another account's.
    func readKnown() {
        let account = calendar.flatMap { calendarAccounts[$0] }
        knownRead?.cancel()
        knownRead = Task { [weak self, app] in
            let read = await app.onEngine { client throws(ClientError) in
                try await client.people(account: account)
            } ?? []
            guard !Task.isCancelled else { return }
            self?.known = read
        }
    }

    private func open(_ edit: EventEditing, id: String) {
        eventID = id
        let form = EventForm(
            title: edit.title, place: edit.place, notes: edit.notes, start: Self.time(edit.start),
            end: Self.time(edit.end, allDayEnd: true), reminder: edit.reminder,
            showAs: ShowAs(rawValue: edit.showAs) ?? .busy, isPrivate: edit.isPrivate)
        opened = form
        details = form
        openedRuleText = edit.rule
        openedRule = edit.ruleParts
        rule = openedRule
        keepsUnreadRule = edit.rule != nil && openedRule == nil
        hasExceptions = edit.exceptions
        let organizer = edit.organizer?.email
        people = edit.attendees.filter { !Self.same($0.email, organizer) }
            .map { Address(name: $0.name, email: $0.email) }
        openedPeople = people.map { $0.email.lowercased() }
        openedGuests = people.map { OutwrightClient.MailAddress(name: nil, email: $0.email) }
        morePeople = edit.attendeesMore
        zoneStorage = edit.zone.flatMap(TimeZone.init(identifier:)) ?? Self.zone(of: form.start) ?? phone.timeZone
        calendar = edit.calendar
    }

    /// An edit time as the editor's kind of time; an all-day end, the engine's last day, as the day
    /// after it.
    static func time(_ time: EditTime, allDayEnd: Bool = false) -> EventTime {
        switch time {
        case let .day(year, month, day):
            guard allDayEnd, (1...12).contains(month) else { return .date(year: year, month: month, day: day) }
            let next = ProlepticClock.date(days: ProlepticClock.days(year: year, month: month, day: day) + 1)
            return .date(year: next.year ?? year, month: next.month ?? month, day: next.day ?? day)
        case .floating, .utc, .zoned: return EventTime(time)
        }
    }

    /// The editor's kind of time as an edit time; an all-day end, the day after the last, as the last.
    static func editTime(_ time: EventTime, allDayEnd: Bool = false) -> EditTime {
        switch time {
        case let .date(year, month, day):
            guard allDayEnd, (1...12).contains(month) else { return .day(year: year, month: month, day: day) }
            let last = ProlepticClock.date(days: ProlepticClock.days(year: year, month: month, day: day) - 1)
            return .day(year: last.year ?? year, month: last.month ?? month, day: last.day ?? day)
        case .floating, .utc, .zoned: return time.editTime
        }
    }
}
