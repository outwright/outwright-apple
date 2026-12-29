// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Observation
import OutwrightClient

/// What the list shows of its rows: all of them grouped by day when it is read, and afterwards only
/// the rows that changed, taken out and put in their days, so an update does no work that grows with
/// the list. The rows a staged move or delete is about are left out, and the open conversation
/// stays while it is read.
extension InboxModel {
    /// Shows every row the list holds, grouped again: a read (`settles`), or a switch showing what the
    /// list kept. A switch to a list with nothing kept leaves the open message to the read.
    func showAll(settles: Bool = true) {
        failed = false
        let before = grouping
        let hidden = pending.hidden
        shownHidden = hidden
        var visible = hidden.isEmpty ? list.rows : list.rows.filter { !hidden.contains($0.id) }
        let kept = keptOpen.flatMap { kept in
            kept.id == selected && !dropsHidden && list.row(kept.id) == nil && list.row(thread: kept.thread) == nil
                ? kept : nil
        }
        keptOpen = kept
        if let kept {
            visible.insert(kept, at: visible.firstIndex { DayGrouping.before(kept, $0) } ?? visible.endIndex)
        }
        grouping.regroup(visible, now: now(), calendar: calendar)
        if let kept {
            verify(kept)
        } else if !settles, list.isEmpty {
            // What was shown before the switch is what the read follows the open message from.
            followFrom = followFrom ?? before
        } else {
            let before = followFrom ?? before
            followFrom = nil
            let open = selected.flatMap { before.row($0) }
            // A row scrolled away has not left the list.
            let leaving = open.map { !grouping.contains($0.id) && !scrolledAway.contains($0.id) } ?? false
            let order = leaving ? before.sections.flatMap(\.rows).map(\.id) : []
            followOpen(leaving ? open : nil, order: order, removed: [])
        }
        if settles { dropsHidden = false }
        publish()
    }

    /// Takes these rows out of what is shown and puts these in, each in its own day; `removed` are
    /// the messages that left the list for good (not merely read or flagged in a filtered list).
    func apply(removing out: [MailRow], inserting added: [MailRow], removed: Set<String> = []) {
        failed = false
        var out = out
        if let kept = keptOpen, kept.id != selected || list.row(thread: kept.thread) != nil {
            out.append(kept)
            keptOpen = nil
        }
        let visible = added.filter { !shownHidden.contains($0.id) }
        let open = selected.flatMap { grouping.row($0) }
        let leaving = open.map { open in out.contains { $0.id == open.id } && !visible.contains { $0.id == open.id } }
        let order = leaving == true ? grouping.sections.flatMap(\.rows).map(\.id) : []
        if !out.isEmpty || !visible.isEmpty || grouping.isStale(now: now(), calendar: calendar) {
            grouping.apply(removing: out, inserting: visible, now: now(), calendar: calendar)
        }
        followOpen(leaving == true ? open : nil, order: order, removed: removed)
        publish()
    }

    /// The staged move or delete changed: its rows out, those of one undone back.
    func showHidden() {
        let hidden = pending.hidden
        let out = hidden.subtracting(shownHidden).compactMap { grouping.row($0) }
        let back = shownHidden.subtracting(hidden).compactMap { list.row($0) }
        shownHidden = hidden
        apply(removing: out, inserting: back)
    }

    /// Leaves these messages out of the rows the engine gave.
    func drop(_ messages: Set<String>) {
        let out = messages.compactMap { list.remove($0) }
        guard !out.isEmpty else { return }
        apply(removing: out, inserting: [])
    }

    /// Takes these rows out of what is shown at once, without waiting for the list's queue.
    func hideAtOnce(_ ids: Set<String>) {
        let out = ids.compactMap { grouping.row($0) }
        guard !out.isEmpty else { return }
        shownHidden.formUnion(out.map(\.id))
        apply(removing: out, inserting: [])
    }

    /// Midnight passed, or the time zone changed (`AppModel.clockChanges`): the days' titles and the
    /// rows' labels are worked out again now, after what the list does now.
    func followClock() {
        _ = withObservationTracking {
            app.clockChanges
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                followClock()
                enqueue { [weak self] in self?.apply(removing: [], inserting: []) }
            }
        }
    }

    /// The sections shown, set only when they changed.
    func publish() {
        if sections != grouping.sections { sections = grouping.sections }
        if !selection.isEmpty {
            // A row scrolled away stays chosen: it has not left the list.
            let kept = selection.filter { grouping.contains($0) || scrolledAway.contains($0) }
            if kept != selection { selection = kept }
        }
    }

    /// The open conversation stays in view while it is read: a reply to it moves the selection to its
    /// new newest row, and a message that leaves a filtered list only because it was read or flagged
    /// meanwhile (opening it marks it read) stays until another is opened. Moving it to another folder,
    /// or to Other or Focused, still takes it out. `open` is its row when it just left what is shown,
    /// `order` the ids shown before.
    private func followOpen(_ open: MailRow?, order: [String], removed: Set<String>) {
        guard let open, let id = selected, open.id == id, !grouping.contains(id) else { return }
        if !pending.hidden.contains(id) {
            if let newest = list.row(thread: open.thread), newest.account == open.account,
                grouping.contains(newest.id) {
                selected = newest.id
                return
            }
            if filter != .all, !dropsHidden, !removed.contains(id) {
                // Shown as it was at once; it goes if the engine says it left the folder (or this side
                // of Focused).
                keptOpen = open
                grouping.apply(removing: [], inserting: [open], now: now(), calendar: calendar)
                verify(open)
                return
            }
        }
        selected = PaneSelection.following(id, old: order, new: grouping.sections.flatMap(\.rows).map(\.id))
    }

    /// Asks the engine whether the kept open message is still in this folder (and this side of
    /// Focused): it stays, as the engine has it now, or goes and the next one is opened.
    private func verify(_ open: MailRow) {
        let (shown, focused, id) = (switches, showsFocusedOther, open.id)
        enqueue { [weak self] in
            guard let self else { return }
            let current = await app.onEngine { client throws(ClientError) in try await client.rows([id]) }
            guard shown == switches, keptOpen?.id == id, let held = grouping.row(id) else { return }
            if var kept = current?.first, kept.folder == open.folder, !focused || kept.focus == open.focus {
                kept.threadCount = open.threadCount
                keptOpen = kept
                grouping.apply(removing: [held], inserting: [kept], now: now(), calendar: calendar)
            } else {
                let order = grouping.sections.flatMap(\.rows).map(\.id)
                keptOpen = nil
                grouping.apply(removing: [held], inserting: [], now: now(), calendar: calendar)
                if selected == id {
                    selected = PaneSelection.following(id, old: order, new: grouping.sections.flatMap(\.rows).map(\.id))
                }
            }
            publish()
        }
    }

    // MARK: - Merging

    /// Fetches again the rows of these threads only, so the owner's place in the list stays. The
    /// threads named until the list gets to it are fetched together: many changed messages (Mark
    /// all read) are one read, not one each.
    func refetch(threads: [String], removed: Set<String> = []) {
        guard !threads.isEmpty || !removed.isEmpty else { return }
        refetching.threads.formUnion(threads)
        refetching.removed.formUnion(removed)
        guard !refetching.queued else { return }
        refetching.queued = true
        enqueue { [weak self] in
            guard let self else { return }
            // The broadcasts of this turn join the read.
            await Task.yield()
            let wanted = refetching
            refetching = Refetching()
            // More conversations named than the list holds and than a page (the rest of mark all
            // read, a large move): reading the list's own pages again costs less than reading each
            // of them, most far below what it shows, and shows the same. A short list (a first
            // sync, a filter of a few) merges what is named, so a burst never keeps reloading it.
            if wanted.threads.count > max(list.count, pageSize) {
                reload()
                await loading?.value
                return
            }
            await merge(threads: Array(wanted.threads), removed: wanted.removed)
        }
    }

    /// The rows of these threads read again and put in their places; `removed` taken out. After a
    /// load under way, so what it reads is never older than what is merged; dropped when the list
    /// was loaded again meanwhile, or another shown, whichever order their work runs in.
    func merge(threads: [String], removed: Set<String> = []) async {
        guard !threads.isEmpty || !removed.isEmpty else { return }
        await loading?.value
        let (wanted, shown, listed) = (loads, switches, key)
        let found = await read(threads: threads)
        guard wanted == loads, shown == switches, listed == key else { return }
        switch found {
        case .success(let fresh):
            put(fresh, threads: threads, removed: removed)
        case .failure:
            failed = true
        }
    }

    /// The rows of these threads as the list in view has them, at most 500 threads a read
    /// (mail.list's limit).
    private func read(threads: [String]) async -> Result<[MailRow], ClientError> {
        let (folder, focus, filter) = (scope.folder, focus, filter)
        return await app.onEngineResult { client throws(ClientError) in
            var rows: [MailRow] = []
            var start = threads.startIndex
            while start < threads.endIndex {
                let end = threads.index(start, offsetBy: 500, limitedBy: threads.endIndex) ?? threads.endIndex
                rows += try await client.listThreads(
                    Array(threads[start..<end]), folder: folder, focus: focus, filter: filter)
                start = end
            }
            return rows
        }
    }

    /// The threads' rows read again in place of those held, `removed` taken out; a row older than
    /// the rows loaded comes with the page it is on, and one newer than the pages let go of above
    /// with its page when that is read again.
    private func put(_ fresh: [MailRow], threads: [String], removed: Set<String>) {
        let oldest = next == nil ? nil : list.last
        let above = pagesAbove.last?.last
        var out: [MailRow] = []
        for thread in Set(threads) {
            if let row = list.row(thread: thread), let taken = list.remove(row.id) { out.append(taken) }
        }
        for id in removed {
            if let taken = list.remove(id) { out.append(taken) }
        }
        // A row scrolled away that left the list is no longer chosen; one changed is kept as it is now.
        backFromAway(removed)
        for row in fresh where awayRows[row.id] != nil { awayRows[row.id] = row }
        var added: [MailRow] = []
        for row in fresh where oldest.map({ row.date >= $0.date }) ?? true {
            if let above, !DayGrouping.before(above, row) { continue }
            out += list.insert(row)
            added.append(row)
        }
        apply(removing: out, inserting: added, removed: removed)
    }
}
