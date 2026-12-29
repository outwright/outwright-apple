// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

extension AppModel {
    /// The engine's status moved: the calendar's reads follow it, and the calls waiting for the engine
    /// go on once it answers.
    func engineStatusChanged() {
        keepCalendarReads()
        // Where nothing brings the engine back at once (the phone's, linked in), what waits for it is given up.
        let ended = engineStatus == .gone && !capabilities.reachesDaemon
        guard engineStatus == .ready || ended else { return }
        let waiting = engineWaiters
        engineWaiters = [:]
        for entry in waiting.values { entry.resume(returning: !ended) }
    }

    /// Whether the task is a start's reading of what the screens show: it never waits for an engine
    /// that was lost under it (`engineThere`), as the next start is what brings the engine back.
    @TaskLocal static var answering = false

    /// Waits until the engine answers: at once when it does (suspended or not, the engine parks a
    /// call made during a change of mode); while it starts or is gone, until it does. False only
    /// when the calling task is cancelled, or the engine is gone where the app does not reach one
    /// again on its own (the phone's: the next return to the front starts it afresh).
    func engineThere() async -> Bool {
        if engineStatus == .ready { return true }
        if engineStatus == .gone, Self.answering || !capabilities.reachesDaemon { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (waiting: CheckedContinuation<Bool, Never>) in
                if engineStatus == .ready {
                    waiting.resume(returning: true)
                } else if Task.isCancelled {
                    waiting.resume(returning: false)
                } else {
                    engineWaiters[id] = waiting
                }
            }
        } onCancel: {
            Task { @MainActor in self.engineWaiters.removeValue(forKey: id)?.resume(returning: false) }
        }
    }
}
