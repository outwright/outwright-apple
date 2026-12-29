// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Synchronization

/// The one-shot engine of one piece of background work, closed once: by the work when it is done,
/// or by the window at its deadline or when iOS ends its background task. A close waits for one
/// already under way, and the window's end for an open under way, so whoever asks returns only once
/// the home is let go.
actor OneShotWindow {
    private let open: @Sendable () async -> OneShotOpening
    private var engine: OneShotEngine?
    private var pending: Task<OneShotOpening, Never>?
    private var closing: Task<Void, Never>?
    /// Whether the window has ended, set at once from iOS's expiry handler, so an engine whose open
    /// finishes after it is closed and never handed to the work.
    private let over = Mutex(false)
    private var ended: Bool { over.withLock { $0 } }
    /// The open engine's interrupt, reached at once from iOS's expiry handler.
    private let interrupting = Mutex<(@Sendable () -> Void)?>(nil)

    init(open: @escaping @Sendable () async -> OneShotOpening) {
        self.open = open
    }

    /// Opens the engine for the work; once the window has ended, nothing opens, and an engine that
    /// opens after its end is closed at once.
    func opening() async -> OneShotOpening {
        guard !ended else { return .failed(cause: "the work's time was up") }
        let open = open
        let pending = Task { await self.settle(await open()) }
        self.pending = pending
        return await pending.value
    }

    private func settle(_ opened: OneShotOpening) async -> OneShotOpening {
        guard case .opened(let engine) = opened else { return opened }
        self.engine = engine
        interrupting.withLock { $0 = engine.interrupt }
        guard !ended else {
            engine.interrupt()
            await close()
            return .failed(cause: "the work's time was up")
        }
        return .opened(OneShotEngine(
            connection: engine.connection, refresh: engine.refresh,
            close: { [weak self] in await self?.close() }, interrupt: engine.interrupt))
    }

    /// Ends the window and interrupts the work under way at once, as iOS's expiry handler needs:
    /// nothing opens after it, and an open under way is closed when it finishes.
    nonisolated func interrupt() {
        over.withLock { $0 = true }
        interrupting.withLock { $0 }?()
    }

    /// The window's end (its deadline, or iOS ending the task): an open under way is waited for,
    /// the work under way interrupted and the engine closed, which fails every call still waiting
    /// on it.
    func end() async {
        over.withLock { $0 = true }
        if let pending { _ = await pending.value }
        guard let engine else { return }
        if closing == nil { engine.interrupt() }
        await close()
    }

    /// Closes the engine once, and waits for that close.
    func close() async {
        guard let engine else { return }
        let closing = self.closing ?? Task { await engine.close() }
        self.closing = closing
        await closing.value
    }
}

extension PhoneBackground {
    /// Background work in iOS's window: under a background task of its own, begun before anything
    /// and ended only once the one-shot engine has closed, and bounded by `deadline` (#301). At the
    /// deadline, or when iOS ends the task, the engine under way is interrupted and closed, so the
    /// app is never suspended holding the home's lock or the store.
    func inWindow<Result: Sendable>(
        until deadline: Date, tasks: any GraceTasks, wait: @escaping @Sendable (Date) async -> Void,
        oneShot: @escaping @Sendable () async -> OneShotOpening,
        _ work: (_ open: @escaping @Sendable () async -> OneShotOpening) async -> Result
    ) async -> Result {
        let window = OneShotWindow(open: oneShot)
        let began = tasks.begin {
            // iOS's time is up: the work is interrupted at once, and the task ends once the
            // engine has closed (iOS gives a moment after this handler).
            window.interrupt()
            Task { @MainActor in
                await window.end()
                tasks.end()
            }
        }
        let timer = Task {
            await wait(deadline)
            guard !Task.isCancelled else { return }
            await window.end()
        }
        let result = await work { await window.opening() }
        timer.cancel()
        await window.end()
        if began { tasks.end() }
        return result
    }
}
