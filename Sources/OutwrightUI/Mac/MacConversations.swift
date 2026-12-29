// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
public import Observation
public import OutwrightClient

/// The conversations opened in the Mac list, as Outlook has them: a conversation's chevron lists
/// its messages under its row, newest first; a message chosen there opens the conversation in the
/// reading pane at that message. A conversation that leaves the list closes.
@MainActor @Observable
public final class MacConversations {
    @ObservationIgnored let app: AppModel
    @ObservationIgnored let selection: MacMailSelection
    /// Each open conversation's messages, by its account and thread, with the row they were read for.
    private var open: [Key: Opened] = [:]
    /// The reads of conversations under way (for tests).
    @ObservationIgnored private var reading: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var reads = 0

    private struct Opened {
        /// The conversation's row as it was when read: its newest message, its count and its looks.
        var row: MailRow
        /// None until the first read comes.
        var messages: [MailRow] = []
        /// The last read failed: its row alone is listed, and the problem said.
        var failed = false
    }

    private struct Key: Hashable {
        var account: String
        var thread: String
        init(_ row: MailRow) {
            account = row.account
            thread = row.thread
        }
    }

    public init(app: AppModel, selection: MacMailSelection) {
        self.app = app
        self.selection = selection
    }

    public func isExpanded(_ row: MailRow) -> Bool { open[Key(row)] != nil }

    /// The open conversation's messages, newest first; none while it is closed.
    public func messages(of row: MailRow) -> [MailRow] { open[Key(row)]?.messages ?? [] }

    /// The open conversation's messages could not be read.
    public func readFailed(_ row: MailRow) -> Bool { open[Key(row)]?.failed ?? false }

    /// A conversation is being read.
    var isReading: Bool { !reading.isEmpty }

    /// Waits for the reads under way (for tests).
    func settled() async {
        while let task = reading.values.first { await task.value }
    }

    /// Opens the conversation, its messages read from the engine, or closes it. It opens at once, so a
    /// second click while it is read closes it.
    public func toggle(_ row: MailRow) async {
        let key = Key(row)
        guard open[key] == nil else {
            open[key] = nil
            return
        }
        open[key] = Opened(row: row)
        await readAgain(key, for: row).value
    }

    /// A message of an open conversation chosen: the conversation opens in the pane at that message.
    public func choose(_ message: String, in row: MailRow) {
        selection.rows = [row.id]
        selection.choose(message)
    }

    /// The list changed: conversations no longer in it, or down to one message, close, and those still
    /// open are read again when their row changed (a message came or went, read or flagged).
    public func rowsChanged(_ rows: [MailRow]) {
        // None open, as mostly: nothing to look up in the list.
        guard !open.isEmpty else { return }
        let listed = Dictionary(rows.map { (Key($0), $0) }, uniquingKeysWith: { first, _ in first })
        for key in open.keys where (listed[key]?.threadCount ?? 0) < 2 { open[key] = nil }
        for (key, opened) in open {
            guard let row = listed[key], row != opened.row else { continue }
            _ = readAgain(key, for: row)
        }
    }

    /// Reads the conversation for its row as listed now; what a read finds is kept only while the
    /// conversation is open for that same row, so a read overtaken by a close or a change is dropped.
    private func readAgain(_ key: Key, for row: MailRow) -> Task<Void, Never> {
        // Read for this row from now on, so another change meanwhile does not read it twice.
        open[key]?.row = row
        reads &+= 1
        let number = reads
        let task = Task { [weak self] in
            guard let self else { return }
            let messages = await self.read(row)
            if self.open[key]?.row == row {
                self.open[key]?.messages = messages ?? [row]
                self.open[key]?.failed = messages == nil
            }
            self.reading[number] = nil
        }
        reading[number] = task
        return task
    }

    /// The conversation's messages as the reading pane has them: those the engine shows with the
    /// row (in Deleted and Junk only when it is listed there), newest first, and none waiting out an
    /// undo window. Nil when the engine could not read it.
    private func read(_ row: MailRow) async -> [MailRow]? {
        let (thread, opened) = (row.thread, row.id)
        let found: [MailRow]
        let read = await app.onEngineResult { client throws(ClientError) in
            try await client.thread(thread, opened: opened)
        }
        switch read {
        case .success(let rows): found = rows
        case .failure: return nil
        }
        let hidden = app.pendingMail.hidden
        let messages = found.filter { !hidden.contains($0.id) }
        return (messages.isEmpty ? [row] : messages).sorted { $0.date > $1.date }
    }
}
#endif
