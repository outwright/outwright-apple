// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Observation
public import OutwrightClient

/// What the list does to its conversations: moves and deletes through the undo window, changes made
/// at once, selection mode and Mark all read, each a command of the engine.
extension InboxModel {
    // MARK: Acting on conversations

    /// The rows of the list with these ids, in its order: those shown, and those scrolled away.
    func rows(_ ids: Set<String>) -> [MailRow] {
        ids.compactMap { grouping.row($0) ?? awayRows[$0] }.sorted(by: DayGrouping.before)
    }

    func row(_ id: String) -> MailRow? {
        grouping.row(id)
    }

    /// The messages of the rows' conversations in their folders, as the engine has them (the rows
    /// themselves at least). A row that is its conversation's only message is that conversation:
    /// the engine is asked only about the others, a few at a time.
    func conversations(_ rows: [MailRow]) async -> [MailRow] {
        let asked = rows.indices.filter { rows[$0].threadCount > 1 }
        var found: [Int: [MailRow]] = [:]
        if !asked.isEmpty {
            found = await withTaskGroup(of: ThreadRead.self) { group -> [Int: [MailRow]] in
                var read: [Int: [MailRow]] = [:]
                for (number, slot) in asked.enumerated() {
                    if number >= Self.threadsAtOnce, let done = await group.next() { read[done.slot] = done.rows }
                    let row = rows[slot]
                    group.addTask { await ThreadRead(slot: slot, rows: self.thread(of: row)) }
                }
                for await done in group { read[done.slot] = done.rows }
                return read
            }
        }
        return rows.indices.flatMap { slot in
            let thread = found[slot] ?? []
            return thread.isEmpty ? [rows[slot]] : thread
        }
    }

    /// The most conversations asked about at once.
    static let threadsAtOnce = 8

    /// One conversation's messages read, by its row's place.
    struct ThreadRead: Sendable {
        let slot: Int
        let rows: [MailRow]
    }

    /// The messages of the row's conversation in its folder; none when the engine could not say.
    private func thread(of row: MailRow) async -> [MailRow] {
        await app.onEngine { client throws(ClientError) in
            try await client.thread(row.thread, folder: row.folder)
        } ?? []
    }

    /// Stages an action on every message of the rows' conversations, leaving them out of the list.
    private func stageMove(
        _ ids: Set<String>, text: @escaping (Int) -> String, change: @escaping ([String]) -> MailChange
    ) {
        let chosen = rows(ids)
        guard !chosen.isEmpty else { return }
        selection = []
        // Out of the list at once; their conversations are read before the batch is staged.
        let rowIDs = Set(chosen.map(\.id))
        pending.prepare(rowIDs)
        hideAtOnce(rowIDs)
        enqueue { [weak self] in
            guard let self else { return }
            let messages = await conversations(chosen)
            var unread: [String: Int] = [:]
            for message in messages where message.unread { unread[message.folder, default: 0] += 1 }
            pending.stage(
                [change(messages.map(\.id))], hiding: Set(messages.map(\.id)).union(rowIDs), text: text(chosen.count),
                unread: unread, prepared: rowIDs)
        }
    }

    public func delete(_ ids: Set<String>) {
        stageMove(ids, text: UndoText.deleted) { .delete($0) }
    }

    public func archive(_ ids: Set<String>) {
        stageMove(ids, text: UndoText.archived) { .archive($0) }
    }

    /// Reports the conversations as junk or phishing (to Junk) or not junk (to the Inbox).
    public func report(_ ids: Set<String>, _ kind: MailReport) {
        stageMove(ids, text: UndoText.reported(kind)) { .report($0, kind) }
    }

    /// Blocks the sender of the one row chosen: the row goes to Junk after the undo window, their
    /// mail after it too. The owner's own addresses are never blocked.
    public func blockSender(_ ids: Set<String>) {
        let chosen = rows(ids)
        guard chosen.count == 1, let row = chosen.first, !row.from.email.isEmpty else { return }
        let own = app.engineAccounts.first { $0.id == row.account }?.ownAddresses ?? []
        guard !own.contains(row.from.email.lowercased()) else { return }
        selection = []
        hideAtOnce([row.id])
        let unread = row.unread ? [row.folder: 1] : [:]
        pending.stage([.block([row.id])], hiding: [row.id], text: UndoText.blocked(row.senderName), unread: unread)
    }

    public func move(_ ids: Set<String>, to folder: String) {
        let name = app.engineFolders.first { $0.id == folder }.map(FolderNames.name) ?? ""
        stageMove(ids, text: { UndoText.moved($0, to: name) }, change: { .move($0, folder: folder) })
    }

    /// Deletes the conversations for good (from Trash), at once: the owner was asked.
    public func deleteForGood(_ ids: Set<String>) {
        let chosen = rows(ids)
        selection = []
        nowOnConversations(chosen) { .delete($0) }
    }

    /// The folders the rows can be moved to: those of their account, when they are all of one.
    public func moveTargets(_ ids: Set<String>) -> [MailFolderNode] {
        let chosen = rows(ids)
        let accounts = Set(chosen.map(\.account))
        guard accounts.count == 1, let account = accounts.first else { return [] }
        let current = Set(chosen.map(\.folder))
        return DrawerModel.tree(app.engineFolders.filter { $0.account == account })
            .filter { current.count != 1 || !current.contains($0.folder.id) }
    }

    /// A change made at once to the rows, without undo (only moves and deletes wait out the
    /// window). A staged batch that holds any of the same messages is committed first, so the
    /// changes reach the engine in order; the rows' threads are listed again after.
    func now(_ rows: [MailRow], _ change: @escaping ([String]) -> MailChange) {
        guard !rows.isEmpty else { return }
        let threads = Array(Set(rows.map(\.thread)))
        let made = change(rows.map(\.id))
        let shown = switches
        enqueue { [weak self] in
            guard let self else { return }
            await pending.settle(before: made.ids)
            let done = await app.onEngine { client throws(ClientError) in try await client.change(made) }
            // Another list shown meanwhile reads its own.
            if shown == switches { await merge(threads: threads) }
            if done == nil { failed = true }
        }
    }

    /// A change made at once to every message of the rows' conversations.
    func nowOnConversations(_ rows: [MailRow], _ change: @escaping ([String]) -> MailChange) {
        guard !rows.isEmpty else { return }
        let threads = Array(Set(rows.map(\.thread)))
        let shown = switches
        enqueue { [weak self] in
            guard let self else { return }
            let made = change(await conversations(rows).map(\.id))
            await pending.settle(before: made.ids)
            let done = await app.onEngine { client throws(ClientError) in try await client.change(made) }
            if shown == switches { await merge(threads: threads) }
            if done == nil { failed = true }
        }
    }

    /// Rows carry their account's colour where they mix accounts: All inboxes with more than one.
    var showsAccountColors: Bool { !accountColors.isEmpty }

    /// The colour (0 to 7) the account's rows are marked with; nil where rows don't mix accounts.
    public func accountColor(_ account: String) -> Int? { accountColors[account] }

    /// Keeps `accountColors` as the accounts and the scope are: worked out again when either
    /// changes, and set only when it comes to something else (a sync moving on changes nothing).
    func followAccountColors() {
        let colors = withObservationTracking { () -> [String: Int] in
            guard case .allAccounts = scope, app.engineAccounts.count > 1 else { return [:] }
            return Dictionary(app.engineAccounts.map { ($0.id, $0.color) }, uniquingKeysWith: { first, _ in first })
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followAccountColors() }
        }
        if colors != accountColors { accountColors = colors }
    }

    // MARK: Selection

    public var isSelecting: Bool { !selection.isEmpty }

    /// A long press: selection mode starts with the row, or the row joins it.
    public func beginSelecting(_ id: String) {
        selection.insert(id)
    }

    public func toggleSelection(_ id: String) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    public var allSelected: Bool {
        let all = sections.flatMap(\.rows)
        return !all.isEmpty && all.allSatisfy { selection.contains($0.id) }
    }

    public func selectAll() {
        selection = Set(sections.flatMap(\.rows).map(\.id))
    }

    public func endSelecting() {
        selection = []
    }

    public func archiveSelected() { archive(selection) }
    public func deleteSelected() { delete(selection) }
    public func deleteSelectedForGood() { deleteForGood(selection) }
    public func moveSelected(to folder: String) { move(selection, to: folder) }
    public func reportSelected(_ kind: MailReport) { report(selection, kind) }

    /// Every selected row is flagged (Flag then unflags them).
    public var selectionIsFlagged: Bool { rows(selection).allSatisfy(\.flagged) }
    /// Every selected row is read (Read then marks them unread).
    public var selectionIsRead: Bool { rows(selection).allSatisfy { !$0.unread } }

    /// Flags the selected rows, or unflags them when all are flagged; at once.
    public func flagSelected() {
        let chosen = rows(selection)
        guard !chosen.isEmpty else { return }
        let value = !selectionIsFlagged
        selection = []
        now(chosen) { .flagged($0, value) }
    }

    /// Marks the selected conversations read, or unread when all are read; at once.
    public func readSelected() {
        let chosen = rows(selection)
        guard !chosen.isEmpty else { return }
        let value = !selectionIsRead
        selection = []
        nowOnConversations(chosen) { .read($0, value) }
    }

    /// Flags the rows, or unflags them when all are flagged; at once (the Mac's list, its toolbar
    /// and its menu, acting on the rows chosen there).
    public func toggleFlag(_ ids: Set<String>) {
        let chosen = rows(ids)
        guard !chosen.isEmpty else { return }
        let value = !chosen.allSatisfy(\.flagged)
        now(chosen) { .flagged($0, value) }
    }

    /// Marks the rows' conversations read or unread; at once.
    public func markRead(_ ids: Set<String>, _ read: Bool) {
        nowOnConversations(rows(ids)) { .read($0, read) }
    }

    /// Every unread message of the folder in view (every Inbox for all accounts) is marked read, not
    /// only the rows loaded.
    public func markAllRead() {
        let folder = scope.folder
        enqueue { [weak self] in
            guard let self else { return }
            await pending.commit()
            let marked = await app.onEngine { client throws(ClientError) in
                try await client.markAllRead(folder: folder)
            }
            await load()
            if marked == nil { failed = true }
        }
    }
}
