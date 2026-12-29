// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import BackgroundTasks
import Foundation
import OutwrightClient
import OutwrightPhone
import OutwrightUI
import UIKit

/// UIKit's background task, one per suspension of the engine (`EngineGrace`).
@MainActor
final class UIKitGraceTasks: GraceTasks {
    private var task = UIBackgroundTaskIdentifier.invalid

    var remaining: TimeInterval { UIApplication.shared.backgroundTimeRemaining }

    func begin(expired: @escaping @MainActor () -> Void) -> Bool {
        task = UIApplication.shared.beginBackgroundTask(withName: "Outwright engine") {
            MainActor.assumeIsolated { expired() }
        }
        return task != .invalid
    }

    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

/// iOS's scheduler of background app refresh (`BackgroundRefresh`).
struct SystemRefreshScheduler: RefreshScheduling {
    func cancel(_ identifier: String) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }

    func submit(_ identifier: String, earliest: Date) throws(PlatformError) {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = earliest
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // The identifier missing from BGTaskSchedulerPermittedIdentifiers is our build's fault.
            let missing = (error as? BGTaskScheduler.Error)?.code == .notPermitted
            throw PlatformError(text: PhoneLog.cause(error), isBuildFault: missing)
        }
    }
}
