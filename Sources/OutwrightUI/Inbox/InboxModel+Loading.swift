// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// How the list is read from the engine: a switch shows what the list kept at once and reads its
/// pages again ahead of everything queued, cancelling the read it replaces; the end of the list reads
/// the page after the last row by the engine's cursor, then older mail from the servers.
extension InboxModel {
    /// Another list is shown: the one left is kept, the one shown shows what it kept (nothing, the
    /// first time) at once, and the pages it holds are read again now, the read of the one left
    /// cancelled.
    func switchList(from old: ListKey) {
        switches &+= 1
        // A list scrolled far (pages let go of above) is shown again from its top, read anew.
        if pagesAbove.isEmpty {
            cache.keep(ListCache.Kept(rows: list.rows, next: next, lastPage: lastPage, pages: heldPages), for: old)
        }
        refetching = Refetching()
        serverMayHaveMore = true
        let kept = cache.kept(for: key)
        list.replace(with: kept?.rows ?? [])
        next = kept?.next
        lastPage = kept?.lastPage
        heldPages = kept?.pages ?? []
        letGoOfWindow()
        limit = max(Self.page, list.count)
        showAll(settles: false)
        reload()
    }

    /// Reads the pages the list holds again now, cancelling a read of them under way.
    public func reload() {
        loading?.cancel()
        loading = Task { [weak self] in await self?.load() }
    }

    /// One page as read: where it was read from (nil: the list's top) and what came.
    struct ReadPage: Sendable {
        var start: String?
        var rows: [MailRow]
        var next: String?

        var held: HeldPage { HeldPage(start: start, next: next, last: rows.last) }
    }

    /// The pages the list holds read again, from where the topmost starts and each from where the
    /// one before it ends now, never more than the window: what came or went anywhere in them shows,
    /// the owner's place stays (the pages let go of above stay so), and no row falls between two
    /// pages when one ends elsewhere than it did.
    func load() async {
        loads &+= 1
        let wanted = loads
        let (folder, focus, filter) = (scope.folder, focus, filter)
        let start = heldPages.first?.start
        let count = min(max(heldPages.count, 1), Self.pagesHeld)
        let found = await app.onEngineResult { client throws(ClientError) -> [ReadPage] in
            let first = if let start {
                try await client.list(folder: nil, cursor: start)
            } else {
                try await client.list(folder: folder, focus: focus, filter: filter, limit: Self.page)
            }
            var pages = [ReadPage(start: start, rows: first.rows, next: first.next)]
            while pages.count < count, let cursor = pages.last?.next {
                let read = try await client.list(folder: nil, cursor: cursor)
                pages.append(ReadPage(start: cursor, rows: read.rows, next: read.next))
            }
            return pages
        }
        guard wanted == loads, !Task.isCancelled else { return }
        switch found {
        case .success(let pages):
            takeWindow(pages)
            showAll()
        case .failure(let error):
            // Asked before the engine answers or while it is suspended: it lists again when it does.
            guard !app.engineAnswersLater(error) else { return }
            failed = true
        }
    }

    /// The pages read again in place of those the list held.
    private func takeWindow(_ pages: [ReadPage]) {
        list.replace(with: pages.flatMap(\.rows))
        heldPages = pages.map(\.held)
        next = heldPages.last?.next
        lastPage = heldPages.last?.start
        backFromAway(list.rows.map(\.id))
    }

    /// The end of the list was reached: the engine's page after the last row, else older mail from
    /// the servers while they have any. A fetch that failed adds no page, so the end of the list asks
    /// again only when it is reached again, not over and over while it is in view. A reload that
    /// overtakes the read makes it read again from where the list ends then, a few times at most.
    public func loadMore() async {
        for _ in 0..<Self.overtakenReads {
            guard !isLoadingOlder else { return }
            await settled()
            guard await readMore() == .overtaken else { return }
        }
    }

    /// The end of the list stayed in view while the list grew, the owner not scrolling: it reads on
    /// by itself only while the list holds less than a page, which a screen may show whole, and never
    /// so far that a page is let go of above. So a list never pages itself down past its newest mail.
    public func loadMoreInView() async {
        await settled()
        guard list.count < Self.page, heldPages.count < Self.pagesHeld else { return }
        await loadMore()
    }

    /// How many times a read at an end of the list is begun again when reloads keep overtaking it.
    nonisolated static let overtakenReads = 3

    enum Reading: Equatable {
        case done
        /// A reload read the list meanwhile: what was read may not meet what it holds now.
        case overtaken
    }

    private func readMore() async -> Reading {
        if let cursor = next { return await readNext(from: cursor) }
        return await readOlder()
    }

    /// The engine's page after the last row.
    private func readNext(from cursor: String) async -> Reading {
        let (shown, wanted) = (switches, loads)
        let found = await app.onEngineResult { client throws(ClientError) in
            try await client.list(folder: nil, cursor: cursor)
        }
        guard shown == switches else { return .done }
        guard wanted == loads else { return .overtaken }
        guard case .success(let page) = found else { return .done }
        add(page, from: cursor)
        limit += Self.page
        return .done
    }

    /// Older mail from the servers, then the last page read again from where it started.
    private func readOlder() async -> Reading {
        let (shown, wanted) = (switches, loads)
        guard serverMayHaveMore else { return .done }
        isLoadingOlder = true
        let folder = scope.folder
        let older = await app.onEngineResult { client throws(ClientError) in
            try await client.fetchOlder(folder: folder)
        }
        isLoadingOlder = false
        guard shown == switches, case .success(let more) = older else { return .done }
        serverMayHaveMore = more
        guard wanted == loads else { return .overtaken }
        // What came lies after the last page read: that page again, from where it started.
        let (from, focus, filter) = (lastPage, focus, filter)
        let found = await app.onEngineResult { client throws(ClientError) -> MailPage in
            guard let from else {
                return try await client.list(folder: folder, focus: focus, filter: filter, limit: Self.page)
            }
            return try await client.list(folder: folder, cursor: from)
        }
        guard shown == switches else { return .done }
        guard wanted == loads else { return .overtaken }
        guard case .success(let page) = found else { return .done }
        // Nothing came into the list (older mail of conversations already shown): no page more, so
        // the end of the list, still in view, does not ask the servers again by itself.
        if add(page, from: from) { limit += Self.page }
        return .done
    }

    /// A page after the rows held: its rows put in, each in its own day. Whether any row was put in.
    @discardableResult
    private func add(_ page: MailPage, from cursor: String?) -> Bool {
        var removed: [MailRow] = []
        var added: [MailRow] = []
        for row in page.rows {
            if let held = list.row(thread: row.thread), !DayGrouping.before(row, held) { continue }
            removed += list.insert(row)
            added.append(row)
        }
        next = page.next
        lastPage = cursor
        // The last page read again (older mail came after it) is the same page, read further.
        let held = HeldPage(start: cursor, next: page.next, last: page.rows.last)
        if let index = heldPages.indices.last, heldPages[index].start == cursor {
            heldPages[index] = HeldPage(start: cursor, next: page.next, last: page.rows.last ?? heldPages[index].last)
        } else {
            heldPages.append(held)
        }
        apply(removing: removed, inserting: added)
        while heldPages.count > Self.pagesHeld { letGoOfTopPage() }
        return !added.isEmpty
    }
}
