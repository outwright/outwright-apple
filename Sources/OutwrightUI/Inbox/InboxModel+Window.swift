// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// One page of the list as it was read: where it was read from (nil: the list's top), where the page
/// after it starts, and its last row then, which is where it ends.
struct HeldPage: Equatable, Sendable {
    var start: String?
    var next: String?
    var last: MailRow?
}

/// The list holds a window of `pagesHeld` pages at most: a page read at its end lets go of the page at
/// its top, a page read again above lets go of the one at its end, and each is read again by its cursor
/// when it comes back into view. So what the list draws never grows with how far the owner scrolled.
/// The rows let go of have not left the list: the open conversation stays open, and the selection
/// stays, an action on it acting on them too.
extension InboxModel {
    /// Forgets the pages let go of: the list starts at its top.
    func letGoOfWindow() {
        pagesAbove = []
        scrolledAway = []
        awayRows = [:]
        if hasMoreAbove { hasMoreAbove = false }
    }

    /// Lets go of the page at the top of the window.
    func letGoOfTopPage() {
        guard heldPages.count > 1 else { return }
        let top = heldPages.removeFirst()
        var out: [MailRow] = []
        if let boundary = top.last {
            // Every row up to the page's last, as it ends where the next page starts.
            while let first = list.rows.first, !DayGrouping.before(boundary, first), let taken = list.remove(first.id) {
                out.append(taken)
            }
        }
        pagesAbove.append(top)
        if !hasMoreAbove { hasMoreAbove = true }
        letGo(out)
    }

    /// Lets go of the page at the end of the window: the list's end reads it again.
    func letGoOfBottomPage() {
        guard heldPages.count > 1 else { return }
        heldPages.removeLast()
        guard let end = heldPages.last else { return }
        var out: [MailRow] = []
        if let boundary = end.last {
            while let last = list.rows.last, DayGrouping.before(boundary, last), let taken = list.remove(last.id) {
                out.append(taken)
            }
        }
        next = end.next
        lastPage = end.start
        serverMayHaveMore = true
        letGo(out)
    }

    /// Takes the rows out of what is shown as scrolled away: nothing follows them as gone.
    private func letGo(_ rows: [MailRow]) {
        guard !rows.isEmpty else { return }
        markAway(rows)
        grouping.apply(removing: rows, inserting: [], now: now(), calendar: calendar)
        publish()
    }

    /// Keeps the rows as scrolled away.
    func markAway(_ rows: [MailRow]) {
        for row in rows {
            scrolledAway.insert(row.id)
            awayRows[row.id] = row
        }
    }

    /// The rows are held again, or have left the list: no longer scrolled away.
    func backFromAway(_ ids: some Sequence<String>) {
        guard !scrolledAway.isEmpty else { return }
        for id in ids where scrolledAway.remove(id) != nil {
            awayRows[id] = nil
        }
    }

    /// What a read above found: the pages from the one let go of on to where the window starts,
    /// or, when they could not be made to meet it within the window, the list's first page.
    enum ReadAbove: Sendable {
        case pages([ReadPage])
        case top(ReadPage)
    }

    /// The top of what is shown came into view with pages let go of above it: the nearest is read
    /// again by its cursor, and on page by page when mail came meanwhile and it now ends earlier,
    /// until the pages read meet the window; they are put in above, each held on its own, and the
    /// pages at the window's end let go of. They are read on for one page less than the window holds,
    /// so its top page (what is shown) stays: when even that many do not meet it (much mail came
    /// above), the list starts again at its top, as the rows between could not be held at once.
    /// A reload, or a page let go of above by the end of the list, that overtakes the read makes it
    /// read again.
    public func loadAbove() async {
        for _ in 0..<Self.overtakenReads {
            await settled()
            guard await readAbove() == .overtaken else { return }
        }
    }

    private func readAbove() async -> Reading {
        guard let page = pagesAbove.last else { return .done }
        let (shown, wanted) = (switches, loads)
        let (folder, focus, filter) = (scope.folder, focus, filter)
        let most = max(Self.pagesHeld - 1, 1)
        let found = await app.onEngineResult { client throws(ClientError) -> ReadAbove in
            func top() async throws(ClientError) -> ReadPage {
                let read = try await client.list(folder: folder, focus: focus, filter: filter, limit: Self.page)
                return ReadPage(start: nil, rows: read.rows, next: read.next)
            }
            var pages = [page.start == nil ? try await top() : try await Self.read(page.start, client)]
            // Mail came above meanwhile: the page ends before where it ended, so read on to it.
            while let ended = page.last, let last = pages.last?.rows.last, DayGrouping.before(last, ended),
                let cursor = pages.last?.next {
                guard pages.count < most else {
                    if page.start == nil, let first = pages.first { return .top(first) }
                    return .top(try await top())
                }
                pages.append(try await Self.read(cursor, client))
            }
            return .pages(pages)
        }
        guard shown == switches else { return .done }
        // The end of the list let go of more pages above, or a reload read the list meanwhile: what
        // was read may not meet what is held now, so it is read again for that.
        guard pagesAbove.last == page, wanted == loads else { return .overtaken }
        guard case .success(let read) = found else { return .done }
        take(read, for: page)
        return .done
    }

    /// What was read above put in: the pages, the pages at the window's end let go of; or the top.
    private func take(_ read: ReadAbove, for page: HeldPage) {
        switch read {
        case .pages(let pages):
            pagesAbove.removeLast()
            put(above: pages, page: page)
            if hasMoreAbove != !pagesAbove.isEmpty { hasMoreAbove = !pagesAbove.isEmpty }
            while heldPages.count > Self.pagesHeld { letGoOfBottomPage() }
        case .top(let first):
            startAtTop(first)
        }
        aboveReads &+= 1
    }

    /// The page from the cursor.
    nonisolated private static func read(_ cursor: String?, _ client: EngineClient) async throws(ClientError)
        -> ReadPage {
        let read = try await client.list(folder: nil, cursor: cursor)
        return ReadPage(start: cursor, rows: read.rows, next: read.next)
    }

    /// The pages read again above the window put in, each held on its own: their rows between the
    /// page above (still let go of) and the window's top, a thread's newest row only. The last ends
    /// where the page let go of ended, which is where the window starts.
    private func put(above pages: [ReadPage], page: HeldPage) {
        let top = list.rows.first
        let floor = pagesAbove.last?.last
        var out: [MailRow] = []
        var added: [MailRow] = []
        var held: [HeldPage] = []
        for (index, read) in pages.enumerated() {
            for row in read.rows where top.map({ DayGrouping.before(row, $0) }) ?? true {
                if let floor, !DayGrouping.before(floor, row) { continue }
                if let kept = list.row(thread: row.thread), !DayGrouping.before(row, kept) { continue }
                out += list.insert(row)
                added.append(row)
            }
            let isLast = index == pages.index(before: pages.endIndex)
            let ending = HeldPage(start: read.start, next: page.next, last: page.last ?? read.rows.last)
            held.append(isLast ? ending : read.held)
        }
        backFromAway(added.map(\.id))
        heldPages.insert(contentsOf: held, at: 0)
        apply(removing: out, inserting: added)
    }

    /// So much came above that the list starts again at its top: the first page read, what was
    /// held let go of as scrolled away (it has not left the list).
    private func startAtTop(_ first: ReadPage) {
        markAway(list.rows)
        list.replace(with: first.rows)
        heldPages = [first.held]
        next = first.next
        lastPage = nil
        pagesAbove = []
        backFromAway(list.rows.map(\.id))
        if hasMoreAbove { hasMoreAbove = false }
        showAll()
    }
}
