// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import OutwrightUI

/// A background task of UIKit's, one at a time, as the engine's grace has it.
@MainActor
public protocol GraceTasks: AnyObject {
    /// The time iOS gives the task; read while the app is still in front, "unlimited".
    var remaining: TimeInterval { get }
    /// Begins the task, `expired` running when its time is up; false when iOS gave none.
    func begin(expired: @escaping @MainActor () -> Void) -> Bool
    /// Ends the task begun.
    func end()
}

/// The engine's grace on going to the background: a background task, so what was started before (a
/// draft saved, a send, a sync) finishes before the engine lets its files go.
@MainActor
public enum EngineGrace {
    /// What is kept of the background task's time to end it in.
    static let margin: TimeInterval = 3

    /// The engine suspended inside a background task of its own, so what runs (a send, a draft
    /// saved, a sync) gets the time iOS gives to end before the engine lets its files go: `suspend`
    /// is given that time, less a moment to end the task in, and at most the engine's grace. With
    /// no time given it is suspended at once. The task ends once, when the suspension has let every
    /// file go (`suspend` answers whether it did) or when its time is up. Answers what watches the
    /// suspension, which ends once it has (a settle point).
    @discardableResult
    public static func suspendEngine(
        tasks: any GraceTasks, suspend: @escaping @MainActor (Duration) -> Task<Bool, Never>
    ) -> Task<Void, Never> {
        var running = false
        let end = {
            guard running else { return }
            running = false
            tasks.end()
        }
        running = tasks.begin { end() }
        let given = running ? tasks.remaining - margin : 0
        let seconds = min(max(given, 0), AppModel.engineGrace / .seconds(1))
        let work = suspend(.milliseconds(Int64((seconds * 1_000).rounded(.down))))
        return Task {
            // Still holding a file, the task is kept until its time is up (its expiry ends it):
            // the work holding it lets it go as it ends, before iOS suspends the app.
            guard await work.value else { return }
            end()
        }
    }
}
