// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// The calendars and the days as the engine has them.
extension CalendarModel {
    func reloadNow() async {
        // Before the engine answers (at launch) or while it is suspended nothing is read, and
        // nothing shown as failed: the tab reads once it answers (`calendarReads`).
        guard app.calendarReads.ready else { return }
        readShownCalendars()
        if await loadCalendars() {
            calendarsFailed = false
            // A choice that changed has read the days already.
            if forgetGoneCalendars() { return }
        } else {
            calendarsFailed = true
        }
        reloadDays()
        await loadingDays?.value
    }

    /// The calendars shown as the phone keeps them, which may have changed behind the model (an
    /// upgrade's handover finds them again by the engine's ids).
    func readShownCalendars() {
        let kept = (defaults.array(forKey: SettingsKeys.shownCalendars) as? [String]).map(Set.init)
        if kept != shownCalendars { shownCalendars = kept }
    }

    /// The days shown, read from the engine; the calendars are read again only when they change.
    func reloadDays() {
        // Laid out before the engine answers (at launch) or while it is suspended: nothing is
        // read, and nothing shown as failed; the tab reads once it answers.
        guard app.calendarReads.ready else { return }
        followToday()
        let range = shownRange()
        // Day and 3 Day read a week more on each side, for the grid to page into.
        let read = pages ? (adding(-Self.pageMargin, to: range.from), adding(Self.pageMargin, to: range.to)) : range
        dayReads &+= 1
        let number = dayReads
        let paging = pages
        let starts = dayStarts(read)
        daysAsked = paging || (mode == .agenda && !showsWeek) ? nil : range
        loadingDays = Task {
            let events = await occurrences(from: read.0, to: read.1)
            guard number == dayReads else { return }
            guard let events else {
                daysFailed = true
                return
            }
            let columns = columns(starts, events)
            if paging {
                pageDays = columns
                days = columns.filter { $0.day >= range.from && $0.day < range.to }
            } else {
                pageDays = []
                days = columns
            }
            daysFailed = false
        }
        if showsMiniMonth { loadMiniMonth() }
    }

    /// The shown calendars' occurrences in the range; nil when the engine could not be read.
    func occurrences(from: Date, to: Date) async -> [CalendarEventRow]? {
        let shown = shownCalendars.map { Array($0).sorted() }
        return await app.onEngine { client throws(ClientError) in
            try await client.events(from: from, to: to, calendars: shown)
        }
    }

    /// Reads the calendars, by account then the subscribed ones; false when the engine could not be read.
    func loadCalendars() async -> Bool {
        guard let rows = await app.onEngine({ client throws(ClientError) in try await client.calendars() }) else {
            return false
        }
        let chosen = CalendarColors.chosen(defaults)
        let all = rows.map { CalendarColors.applied($0, chosen) }
        var groups: [(account: EngineAccount, calendars: [CalendarRow])] = []
        for account in app.engineAccounts {
            let cals = all.filter { !$0.subscribed && $0.account == account.id }
            if !cals.isEmpty { groups.append((account: account, calendars: cals)) }
        }
        calendarGroups = groups
        subscribedCalendars = all.filter(\.subscribed)
        refusedCounts = Dictionary(all.filter { $0.refused > 0 }.map { ($0.id, $0.refused) }) { first, _ in first }
        subscriptionFailures = Dictionary(all.compactMap { row in row.feedFailure.map { (row.id, $0) } }) { first, _ in
            first
        }
        colors = Dictionary(all.map { ($0.id, $0.colorValue) }) { first, _ in first }
        // Read before the accounts are known, an account's calendars have no account to stand under yet.
        if app.engineAccountsRead { calendarsRead = true }
        return true
    }
}
