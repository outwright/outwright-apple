// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import Synchronization
import Testing

/// What the phone's notifier asks: whether Outwright may notify, once a process and only while the
/// owner was never asked, and never waiting for the answer, so a question left open holds no
/// engine command that handed a reminder.
@Suite struct NotificationPermissionTests {
    /// The system's side, recorded: the settings reads (their answers held until `answer`) and the
    /// questions put.
    final class System: Sendable {
        let reads = Mutex<[@Sendable (Bool) -> Void]>([])
        let questions = Mutex(0)

        func answer(notDetermined: Bool) {
            let waiting = reads.withLock { reads in
                defer { reads = [] }
                return reads
            }
            for read in waiting { read(notDetermined) }
        }

        var permission: NotificationPermission {
            NotificationPermission(
                readStatus: { answer in self.reads.withLock { $0.append(answer) } },
                ask: { self.questions.withLock { $0 += 1 } })
        }
    }

    @Test func theOwnerNeverAskedIsAskedOnceAProcess() {
        let system = System()
        let permission = system.permission
        permission.askOnce()
        system.answer(notDetermined: true)
        permission.askOnce()
        permission.askOnce()
        system.answer(notDetermined: true)
        #expect(system.questions.withLock { $0 } == 1)
        #expect(system.reads.withLock { $0.isEmpty })
    }

    @Test func anOwnerWhoAnsweredIsNotAsked() {
        let system = System()
        let permission = system.permission
        permission.askOnce()
        system.answer(notDetermined: false)
        #expect(system.questions.withLock { $0 } == 0)
    }

    @Test func askingWaitsForNoAnswer() {
        let system = System()
        let permission = system.permission
        // The settings never answer while askOnce runs: it returns all the same, nothing asked yet.
        permission.askOnce()
        #expect(system.questions.withLock { $0 } == 0)
        system.answer(notDetermined: true)
        #expect(system.questions.withLock { $0 } == 1)
    }
}
