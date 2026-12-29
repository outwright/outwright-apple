// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import Observation
public import OutwrightClient

/// Who a message went to, as its header line says it.
public enum RecipientLine: Equatable, Sendable {
    /// The account's own address is among the recipients.
    case you
    /// Names (or addresses) of the recipients, the owner not among them.
    case others([String])
}

/// Who a message went to, as its opened header lists them: To, Cc and (on the owner's own copy of a
/// sent message) Bcc, each as many as a header shows.
public struct RecipientGroups: Equatable, Sendable {
    public static let limit = 100
    public var to: [MailAddress]
    public var cc: [MailAddress]
    public var bcc: [MailAddress]

    public init(to: [MailAddress], cc: [MailAddress], bcc: [MailAddress] = []) {
        self.to = Array(to.prefix(Self.limit))
        self.cc = Array(cc.prefix(Self.limit))
        self.bcc = Array(bcc.prefix(Self.limit))
    }
}

/// One message of the conversation on screen.
public struct ThreadItem: Identifiable, Sendable {
    public var row: MailRow
    public var isExpanded: Bool
    public var content: MessageContent?
    public var isLoading = false
    /// The body could not be fetched or read.
    public var failed = false
    /// The message as the engine holds it while its body is fetched: its row, no body.
    public var held: MailMessage?
    /// The body could not be fetched or read; the row stays shown.
    public var bodyFailed = false
    /// The owner chose Download pictures for this message.
    public var allowsRemote = false
    /// The header is opened to its recipients.
    public var showsDetails = false
    public var id: String { row.id }
}

/// What the reading view does after an action.
public enum ReadingStep: Equatable, Sendable {
    /// Back to the list (on a phone; beside the list the conversation stays, its row selected).
    case close
    /// The conversation stays open.
    case stay
}

/// A conversation as the reading view shows it, from the engine: oldest first, the latest open;
/// opening it marks it read; actions apply to the messages of the folder it was opened from.
@Observable @MainActor
public final class ThreadModel {
    @ObservationIgnored let app: AppModel
    public private(set) var opened: String
    public internal(set) var items: [ThreadItem] = []
    public private(set) var subject = ""
    /// Everything in view was deleted or moved away: the view closes.
    public private(set) var isGone = false
    public internal(set) var failed = false
    /// Opened from Junk: its links and pictures stay shut, and Not junk is offered.
    public private(set) var isInJunk = false
    /// Links and pictures shut: opened from Junk, or from a folder not known yet (Junk's rules, no bar).
    public private(set) var shutsContent = false
    /// Opened from Trash: Delete is for good, and asks first.
    public private(set) var deleteNeedsConfirmation = false
    /// The address of the account the conversation is in.
    /// The account's own and extra addresses, lowercased: mail from or to them is the owner's.
    @ObservationIgnored private(set) var ownerAddresses: Set<String> = []
    /// What the model does now, one thing after another; beside it, an unsubscribe (`leaving`).
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored var leaving: Task<Void, Never>?
    public internal(set) var unsubscribing: [String: UnsubscribeState] = [:]  // ThreadModel+Unsubscribe

    /// `seed` is the message's row as the list shows it: its header shows at once, open, while the
    /// conversation and the text are read.
    public init(app: AppModel, message: String, seed: MailRow? = nil) {
        self.app = app
        opened = message
        if let seed, seed.id == message {
            items = [ThreadItem(row: seed, isExpanded: true)]
            subject = seed.subject
        }
        app.pendingMail.watch(self)
        app.listenToMail(self)
    }

    /// The undo window: its messages are left out.
    public var pending: PendingMail { app.pendingMail }

    /// The newest message of the conversation, which the action bar acts on.
    public var latest: MailRow? { items.last?.row }

    /// Runs `body` after what the model does now.
    func enqueue(_ body: @escaping @MainActor () async -> Void) {
        let previous = work
        work = Task {
            await previous?.value
            await body()
        }
    }

    /// Waits until what the model was asked to do is done (for tests).
    public func settled() async {
        while let current = work {
            await current.value
            if work == current { break }
        }
        await leaving?.value
    }

    /// Asked to open and not open yet (the engine did not answer, or the body is not read): the next
    /// read of the rows opens it, until the owner folds a message.
    @ObservationIgnored private var openWaits = false

    public func open() async {
        openWaits = true
        guard await loadRows() != nil else { return }
        markRead()
        if let last = items.indices.last {
            items[last].isExpanded = true
            await load(at: last)
        }
        openWaits = items.last?.content == nil
    }

    /// The message last gone to (chosen under its conversation's row on the Mac), which the view
    /// scrolls to.
    public internal(set) var shownMessage: String?
    /// Counts the goings to a message, so going to the same one again scrolls there again.
    public internal(set) var showings = 0

    /// A newer message of the same conversation became its row in the list (a reply came in): it joins
    /// the view, and what the owner opened, expanded or allowed stays as it was.
    public func follow(_ message: String) async {
        guard message != opened else { return }
        opened = message
        await open()
    }

    /// The messages of the thread, from the folders that belong with the one it was opened in.
    @discardableResult
    func loadRows() async -> MailRow? {
        let (hidden, opened) = (pending.hidden, opened)
        let read = await app.onEngineResult { client throws(ClientError) in try await client.rows([opened]) }
        guard case .success(let found) = read else {
            // Cancelled (the conversation left), the engine's error is no failure.
            if !Task.isCancelled { failed = true }
            return nil
        }
        guard let row = found.first, !hidden.contains(row.id) else {
            isGone = true
            items = []
            return nil
        }
        ownerAddresses = app.engineAccounts.first { $0.id == row.account }?.ownAddresses ?? []
        let kinds = Dictionary(
            app.engineFolders.filter { $0.account == row.account }.map { ($0.id, $0.kind) },
            uniquingKeysWith: { first, _ in first })
        isInJunk = kinds[row.folder] == .junk
        shutsContent = kinds[row.folder].map { $0 == .junk } ?? true
        deleteNeedsConfirmation = kinds[row.folder] == .trash
        // Which of the thread's messages show with the one opened is the engine's to say.
        let (thread, openedID) = (row.thread, row.id)
        let shown = await app.onEngine { client throws(ClientError) in
            try await client.thread(thread, opened: openedID)
        } ?? [row]
        let rows = shown.filter { !hidden.contains($0.id) }
        let previous = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        items = (rows.isEmpty ? [row] : rows).map { row in
            var item = previous[row.id] ?? ThreadItem(row: row, isExpanded: false)
            item.row = row
            return item
        }
        if let shown = items.first(where: { $0.id == row.id }) { subject = shown.row.subject }
        failed = false
        return row
    }

    public func toggle(_ id: String) async {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        openWaits = false
        items[index].isExpanded.toggle()
        if !items[index].isExpanded { items[index].showsDetails = false }
        if items[index].isExpanded { await load(at: index) }
    }

    /// Reads the message's body again (a key it was signed with came in): what it says now is shown
    /// without the owner opening it again.
    public func reverify(_ id: String) async {
        guard let index = items.firstIndex(where: { $0.id == id }), !items[index].isLoading else { return }
        guard let read = await read(id), let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].content = read.content
        items[index].failed = false
        if read.message.picturesAllowed { allowListedPictures(id) }
        await addPictures(read.pictures, to: id, for: read.content.source)
    }

    /// Opens the message's header to its recipients, or closes it again.
    public func toggleDetails(_ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].showsDetails.toggle()
    }

    public func recipientGroups(of item: ThreadItem) -> RecipientGroups {
        RecipientGroups(to: item.content?.to ?? item.row.to, cc: item.content?.cc ?? [], bcc: item.content?.bcc ?? [])
    }

    public func recipients(of item: ThreadItem) -> RecipientLine {
        let all = (item.content?.to ?? item.held?.to ?? item.row.to) + (item.content?.cc ?? item.held?.cc ?? [])
        if all.contains(where: { ownerAddresses.contains($0.email.lowercased()) }) {
            return .you
        }
        return .others(all.prefix(20).map { $0.name.flatMap { $0.isEmpty ? nil : $0 } ?? $0.email })
    }

    /// Fetches the body when it isn't here, then reads it.
    func load(at index: Int) async {
        // Not again while it is being read (closed and opened meanwhile).
        guard items.indices.contains(index), items[index].content == nil, !items[index].isLoading else { return }
        let id = items[index].id
        items[index].isLoading = true
        items[index].bodyFailed = false
        let read = await read(id)
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        // Loading until the text is read, so it never shows blank in between.
        items[index].isLoading = false
        guard let read else {
            // Cancelled (the conversation left), the engine's error is no failure: read when opened again.
            if !Task.isCancelled { items[index].bodyFailed = true }
            return
        }
        // Reading the body may have given the message its own subject (an encrypted mail's, opened).
        items[index].row.subject = read.message.subject
        if id == opened { subject = read.message.subject }
        items[index].content = read.content
        items[index].failed = false
        items[index].bodyFailed = false
        if read.message.picturesAllowed { allowListedPictures(id) }
        await addPictures(read.pictures, to: id, for: read.content.source)
    }

    // MARK: Actions

    /// The messages acted on: those of the conversation in the folder it was opened from.
    private var inFolder: [MailRow] {
        guard let row = items.first(where: { $0.id == opened })?.row else { return [] }
        let rows = items.map(\.row).filter { $0.folder == row.folder }
        return rows.isEmpty ? [row] : rows
    }

    /// Marks the newest message unread, at once: the view goes back to the list after it.
    @discardableResult
    public func markUnread() -> ReadingStep {
        guard let target = inFolder.last else { return .stay }
        if let index = items.firstIndex(where: { $0.id == target.id }) { items[index].row.unread = true }
        // The view goes back to the list: a refusal is said there.
        change(.read([target.id], false), toldInTheList: true)
        return .close
    }

    public func toggleFlag() {
        guard let target = inFolder.last else { return }
        let flagged = !target.flagged
        if let index = items.firstIndex(where: { $0.id == target.id }) { items[index].row.flagged = flagged }
        change(.flagged([target.id], flagged))
    }

    public func delete() { stage(UndoText.deleted) { .delete($0) } }
    public func archive() { stage(UndoText.archived) { .archive($0) } }
    /// Junk or phishing to Junk, not junk to the Inbox, the server told either way.
    public func report(_ kind: MailReport) {
        stage(UndoText.reported(kind)) { .report($0, kind) }
    }
    /// Not junk: the conversation of Junk goes to the Inbox, reported as not junk.
    public func notJunk() { report(.notJunk) }

    /// Block sender is offered: the conversation is not in Junk and has a sender who is not the owner.
    public var canBlockSender: Bool { blockable(nil) != nil }

    /// Block sender is offered on this message of the conversation.
    public func canBlockSender(of message: MailRow) -> Bool { blockable(message) != nil }

    /// Blocks the sender of `message` (the newest message the owner did not send when nil): their
    /// messages of the conversation go to Junk after the undo window, and their mail after it too.
    public func blockSender(of message: MailRow? = nil) {
        guard let target = blockable(message) else { return }
        let address = target.from.email.lowercased()
        let theirs = inFolder.filter { $0.from.email.lowercased() == address }
        stage(
            { _ in UndoText.blocked(target.senderName) }, { .block($0) }, messages: theirs.isEmpty ? [target] : theirs)
    }

    /// The message whose sender Block sender blocks: `message`, else the newest the owner did not
    /// send; nil in Junk, for the owner's own mail and for a From with no address.
    private func blockable(_ message: MailRow?) -> MailRow? {
        guard !isInJunk else { return nil }
        let isTheirs = { (row: MailRow) in
            !row.from.email.isEmpty && !self.ownerAddresses.contains(row.from.email.lowercased())
        }
        if let message { return isTheirs(message) ? message : nil }
        return inFolder.last(where: isTheirs)
    }

    public func move(to folder: String) {
        let name = app.engineFolders.first { $0.id == folder }.map(FolderNames.name) ?? ""
        stage({ UndoText.moved($0, to: name) }, { .move($0, folder: folder) })
    }

    /// Deletes the conversation for good (from Trash), at once: the owner was asked.
    public func deleteForGood() {
        let ids = inFolder.map(\.id)
        guard !ids.isEmpty else { return }
        enqueue { [weak self] in
            guard let self else { return }
            await pending.settle(before: ids)
            let done = await app.onEngine { client throws(ClientError) in try await client.change(.delete(ids)) }
            if done == nil {
                failed = true
                await loadRows()
            } else {
                failed = false
                isGone = true
            }
        }
    }

    /// A move or delete of the conversation waits out the undo window and leaves the view at once.
    private func stage(_ text: (Int) -> String, _ change: ([String]) -> MailChange, messages: [MailRow]? = nil) {
        let messages = messages ?? inFolder
        guard !messages.isEmpty else { return }
        failed = false
        let unread = Dictionary(messages.filter(\.unread).map { ($0.folder, 1) }, uniquingKeysWith: +)
        pending.stage([change(messages.map(\.id))], hiding: Set(messages.map(\.id)), text: text(1), unread: unread)
    }

    /// Sorts the sender (of the newest message the owner did not send) into Focused or Other from
    /// now on, with the mail already here.
    public func setInboxClass(_ focus: MailFocus) {
        let received = items.last { !ownerAddresses.contains($0.row.from.email.lowercased()) }
        guard let received, !received.row.from.email.isEmpty else { return }
        let message = received.id
        enqueue { [weak self] in
            guard let self else { return }
            let moved = await app.onEngine { client throws(ClientError) in
                try await client.focus(sender: message, to: focus)
            }
            failed = moved == nil
            if moved != nil { await loadRows() }
        }
    }

    /// The folders the conversation can be moved to, as the drawer's tree.
    public func folders() -> [MailFolderNode] {
        guard let account = latest?.account else { return [] }
        let current = inFolder.first?.folder
        return DrawerModel.tree(app.engineFolders.filter { $0.account == account }).filter { $0.folder.id != current }
    }

    /// A change made at once, after the staged batch holding any of its messages reached the
    /// engine; `failed` tells of the last change, and the lists too when `toldInTheList` (the view
    /// went back to the list after it).
    private func change(_ made: MailChange, toldInTheList: Bool = false) {
        enqueue { [weak self] in
            guard let self else { return }
            await pending.settle(before: made.ids)
            let done = await app.onEngine { client throws(ClientError) in try await client.change(made) }
            failed = done?.allSatisfy(\.isOK) != true
            if failed, toldInTheList { pending.changeFailed() }
        }
    }

    /// Reads the rows again, or opens the conversation when it waits to, and then the messages shown
    /// from their parts.
    func refreshRows() {
        enqueue { [weak self] in
            guard let self else { return }
            if openWaits { await open() } else { await loadRows() }
            await readShownFromParts()
        }
    }
}

extension ThreadModel {
    /// Marks the conversation's unread messages read, at once (the Mac's Mark as Read).
    public func markRead() {
        let unread = items.filter(\.row.unread).map(\.id)
        guard !unread.isEmpty else { return }
        for index in items.indices { items[index].row.unread = false }
        change(.read(unread, true))
    }
}
