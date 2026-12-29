// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import Observation
public import OutwrightClient

/// What wants to know when the staged mail changes (a list or a conversation leaves out its rows).
@MainActor protocol PendingMailWatcher: AnyObject {
    func pendingMailChanged()
    /// The engine took a batch about these messages: they are out of where they were.
    func pendingMailCommitted(_ messages: Set<String>)
}

extension PendingMailWatcher {
    func pendingMailCommitted(_ messages: Set<String>) {}
}

/// Undo as a deferred commit: a move or delete waits out the undo window before it reaches the
/// engine, and meanwhile the rows it is about are left out of the lists. Undo drops it, so nothing
/// is reversed. A batch is committed when the window ends, when another is staged, and when the
/// app goes to the background. The commits reach the engine one after another, in order.
@Observable @MainActor
public final class PendingMail {
    /// Hands changes to the engine: the messages it changed (or found gone already), nil when it
    /// could not take the changes at all.
    public typealias Commit = @MainActor @Sendable ([MailChange]) async -> Set<String>?

    public struct Batch: Identifiable, Sendable {
        public let id: UUID
        public let changes: [MailChange]
        /// The engine's ids of the messages it is about.
        public let hidden: Set<String>
        /// What the undo toast says, in the interface's language.
        public let text: String
        /// The unread messages it takes from each folder (by the engine's id), which the drawer's
        /// counts leave out meanwhile.
        public let unreadTaken: [String: Int]
    }

    public private(set) var current: Batch?
    /// The last commit failed; cleared when a batch is undone, or staged after a commit that worked.
    public private(set) var failed = false
    public static let window: Duration = .seconds(5)

    /// How a batch reaches the engine; the app sets it once it is made.
    @ObservationIgnored var commitChanges: Commit
    @ObservationIgnored let sleep: @Sendable (Duration) async throws -> Void
    /// The wait for the current batch's window to end.
    @ObservationIgnored var timer: Task<Void, Never>?
    /// The commits under way, the last of them: each waits for the one before.
    @ObservationIgnored private var committing: Task<Void, Never>?
    /// What a batch put aside at once beyond its rows (a mark cleared), put back for the messages
    /// it names: all of them on Undo, those the engine did not take when its commit fails.
    public typealias Restore = @MainActor (Set<String>) -> Void
    @ObservationIgnored private var restorers: [UUID: Restore] = [:]
    /// The messages of batches committed and not yet taken by the engine: still left out, so a
    /// list does not show them again until the engine has moved them.
    private var inFlight: [UUID: Set<String>] = [:]
    @ObservationIgnored private var watchers: [WeakWatcher] = []

    /// `sleep` waits out the window (a test gives its own).
    public init(
        commit: @escaping Commit = { _ in nil },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        commitChanges = commit
        self.sleep = sleep
    }

    /// The rows chosen for a batch still being made (their conversations being read): left out
    /// at once, until `stage` takes them.
    private var preparing: Set<String> = []

    /// The messages left out of the lists now.
    public var hidden: Set<String> {
        inFlight.values.reduce(into: (current?.hidden ?? []).union(preparing)) { $0.formUnion($1) }
    }

    /// Leaves these rows out at once while their batch is made; `stage(…, prepared:)` takes them.
    func prepare(_ ids: Set<String>) {
        preparing.formUnion(ids)
    }

    /// Stages `changes`, committing any earlier batch first; that batch's failure stays shown.
    public func stage(
        _ changes: [MailChange], hiding: Set<String>, text: String, unread: [String: Int] = [:],
        prepared: Set<String> = [], restore: Restore? = nil, putAside: Restore? = nil
    ) {
        preparing.subtract(prepared)
        failed = false
        undone = nil
        undoneOn = nil
        putAside?(Set(changes.flatMap(\.ids)))
        commitNow(notifying: false)
        let batch = Batch(id: UUID(), changes: changes, hidden: hiding, text: text, unreadTaken: unread)
        current = batch
        if let restore { restorers[batch.id] = restore }
        if let putAside { putAsides[batch.id] = putAside }
        let sleep = sleep
        let window = Self.window
        timer = Task { [weak self] in
            do {
                try await sleep(window)
            } catch {
                return
            }
            guard let self, self.current?.id == batch.id else { return }
            self.commitNow()
        }
        notify()
    }

    /// Drops the batch: its rows come back as they were.
    public func undo() {
        guard let batch = current else { return }
        timer?.cancel()
        timer = nil
        current = nil
        failed = false
        let restore = restorers.removeValue(forKey: batch.id)
        restore?(Set(batch.changes.flatMap(\.ids)))
        undone = Undone(batch: batch, restore: restore, putAside: putAsides.removeValue(forKey: batch.id))
        undoneOn = nil
        notify()
    }

    /// A change made at once from a conversation the owner has left (Mark unread on a phone) was
    /// refused: the lists say so, as they do for a batch.
    func changeFailed() {
        failed = true
    }

    /// The batch the last undo dropped, while nothing has been staged since: Redo stages it again.
    @ObservationIgnored private var undone: Undone?
    private struct Undone {
        let batch: Batch
        let restore: Restore?
        let putAside: Restore?
    }
    /// What a batch puts aside at once beyond its rows (a warning taken away), done again on Redo.
    @ObservationIgnored private var putAsides: [UUID: Restore] = [:]
    public var canRedo: Bool { undone != nil }
    /// The undo manager that undid it (`followUndo`), which alone keeps the redo.
    @ObservationIgnored var undoneOn: ObjectIdentifier?

    /// Stages again the batch the last undo dropped, as it was staged.
    public func redo() {
        guard let undone else { return }
        let batch = undone.batch
        stage(
            batch.changes, hiding: batch.hidden, text: batch.text, unread: batch.unreadTaken, restore: undone.restore,
            putAside: undone.putAside)
    }

    /// Hands the batch to the engine now, and waits until every commit so far has reached it.
    public func commit() async {
        await commitNow().value
    }

    /// Hands the batch to the engine at once (the app is going to the background and may be
    /// suspended); the task ends once every commit so far has reached the engine.
    @discardableResult
    func commitNow(notifying: Bool = true) -> Task<Void, Never> {
        if let batch = current {
            timer?.cancel()
            timer = nil
            current = nil
            putAsides.removeValue(forKey: batch.id)
            inFlight[batch.id] = batch.hidden
            let previous = committing
            let commitChanges = commitChanges
            committing = Task { [weak self] in
                await previous?.value
                let taken = await commitChanges(batch.changes) ?? []
                guard let self else { return }
                // Only what the engine took is out; a message it could not change comes back.
                let asked = Set(batch.changes.flatMap(\.ids))
                if !asked.isSubset(of: taken) { self.failed = true }
                let restore = self.restorers.removeValue(forKey: batch.id)
                let missed = asked.subtracting(taken)
                if !missed.isEmpty { restore?(missed) }
                self.inFlight[batch.id] = nil
                let gone = batch.hidden.intersection(taken)
                if !gone.isEmpty { self.notifyCommitted(gone) }
                self.notify()
            }
            if notifying { notify() }
        }
        let last = committing
        return Task { await last?.value }
    }

    /// Commits the staged batch when it holds any of these messages, and waits for every commit
    /// so far: a change made after it then reaches the engine after it.
    func settle(before messages: some Sequence<String>) async {
        if current?.hidden.isDisjoint(with: messages) == false {
            commitNow()
        }
        await committing?.value
    }

    func watch(_ watcher: some PendingMailWatcher) {
        watchers.removeAll { $0.watcher == nil }
        watchers.append(WeakWatcher(watcher: watcher))
    }

    private func notifyCommitted(_ messages: Set<String>) {
        watchers.removeAll { $0.watcher == nil }
        for entry in watchers {
            entry.watcher?.pendingMailCommitted(messages)
        }
    }

    private func notify() {
        watchers.removeAll { $0.watcher == nil }
        for entry in watchers {
            entry.watcher?.pendingMailChanged()
        }
    }

    private struct WeakWatcher {
        weak var watcher: (any PendingMailWatcher)?
    }
}
