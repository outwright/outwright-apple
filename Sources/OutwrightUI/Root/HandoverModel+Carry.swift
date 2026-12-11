// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightHandover

/// What the handover carries beyond the setup file that needs the engine's folders and calendars
/// first: the favourite folders (by account and path) and the calendars shown and coloured (by
/// where they are on their servers). Kept in `HandoverModel.defaults` until each is set or gone.
struct HandoverCarry: Codable, Equatable {
    var favorites: [OldFavorite]
    var calendarView: OldCalendarView?
    /// The engine's ids of the calendars shown on the old phone found so far: the view is narrowed
    /// to them only once every shown one is found, so none the owner had shown is hidden meanwhile.
    var shownFound: [String]?

    var isEmpty: Bool {
        favorites.isEmpty && (calendarView?.calendars.isEmpty ?? true)
    }
}

extension HandoverModel {
    /// What the handover carries that still waits.
    var carry: HandoverCarry? {
        guard let data = defaults.data(forKey: HandoverKeys.carry) else { return nil }
        return try? JSONDecoder().decode(HandoverCarry.self, from: data)
    }

    func keepCarry(_ carry: HandoverCarry?) {
        guard let carry, !carry.isEmpty, let data = try? JSONEncoder().encode(carry) else {
            defaults.removeObject(forKey: HandoverKeys.carry)
            return
        }
        defaults.set(data, forKey: HandoverKeys.carry)
    }

    /// Sets on the engine what the handover carries, as far as the engine has the folders and
    /// calendars: a favourite folder once the account's folders are listed, a calendar's shown and
    /// colour once it is found. One whose account is gone, or not there once the account has
    /// synced, is dropped; one that cannot be set now waits for the next folder or calendar change.
    func applyCarry() async {
        guard let app, !carryRunning, var carry, app.engineStatus == .ready, !app.engineSuspended else { return }
        carryRunning = true
        defer { carryRunning = false }
        carry.favorites = await carriedFavoritesLeft(carry.favorites)
        if let view = carry.calendarView {
            var found = Set(carry.shownFound ?? [])
            carry.calendarView = await carriedCalendarsLeft(view, shownFound: &found)
            carry.shownFound = found.isEmpty ? nil : found.sorted()
        }
        keepCarry(carry)
    }

    /// The favourites set, by account and path; those still waiting.
    private func carriedFavoritesLeft(_ favorites: [OldFavorite]) async -> [OldFavorite] {
        var left: [OldFavorite] = []
        for favorite in favorites {
            if let folder = app?.engineFolders.first(where: {
                $0.account.caseInsensitiveCompare(favorite.account) == .orderedSame && $0.path == favorite.path
            }) {
                if folder.favorite { continue }
                let set = await onEngine { client throws(ClientError) in try await client.setFavorite(folder.id, true) }
                if let set, let app {
                    if let index = app.engineFolders.firstIndex(where: { $0.id == set.id }) {
                        app.engineFolders[index] = set
                    }
                    continue
                }
                left.append(favorite)
            } else if carriedPlaceIsGone(account: favorite.account) {
                continue
            } else {
                left.append(favorite)
            }
        }
        return left
    }

    /// The calendars found: their colour written where the calendar screens keep it, by the
    /// engine's ids, and the view narrowed to those shown once no shown one waits (`shownFound`
    /// holds them meanwhile). Those still waiting.
    private func carriedCalendarsLeft(_ view: OldCalendarView, shownFound: inout Set<String>) async -> OldCalendarView {
        var left: [OldCalendarChoice] = []
        var colors = defaults.dictionary(forKey: SettingsKeys.calendarColors) ?? [:]
        var changed = false
        for choice in view.calendars {
            let found = await onEngineResult { client throws(ClientError) in
                try await client.findCalendar(account: choice.account, href: choice.href)
            }
            switch found {
            case .success(let id?):
                if view.someShown, choice.shown { shownFound.insert(id) }
                if let color = choice.color, colors[id] == nil { colors[id] = color & 0xFF_FFFF }
                changed = true
            case .success(nil):
                // A subscribed calendar came with the setup file, so it is here already or gone.
                if choice.account == nil || carriedPlaceIsGone(account: choice.account ?? "") { continue }
                left.append(choice)
            case .failure:
                left.append(choice)
            }
        }
        let shownWaiting = left.contains(where: \.shown)
        if view.someShown, !shownWaiting, !shownFound.isEmpty {
            // Every calendar shown is found: the view is the old phone's, those created since
            // left out as they were there.
            let shown = Set(defaults.stringArray(forKey: SettingsKeys.shownCalendars) ?? []).union(shownFound)
            defaults.set(shown.sorted(), forKey: SettingsKeys.shownCalendars)
            shownFound = []
            changed = true
        }
        if changed {
            if !colors.isEmpty { defaults.set(colors, forKey: SettingsKeys.calendarColors) }
            app?.calendarChanges &+= 1
        }
        return OldCalendarView(someShown: view.someShown, calendars: left)
    }

    /// Whether a carried folder's or calendar's account is gone from the engine, or has synced
    /// without it: what waits for it never comes.
    private func carriedPlaceIsGone(account: String) -> Bool {
        guard let app else { return false }
        let held = app.engineAccounts.first { $0.id.caseInsensitiveCompare(account) == .orderedSame }
        guard app.engineAccountsRead else { return false }
        guard let held else { return true }
        return app.syncedOnce.contains(held.id)
    }
}
