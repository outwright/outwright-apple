// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization

@testable import OutwrightUI

/// Counts asks from any thread.
final class SetupAsked: Sendable {
    private let count = Mutex(0)
    var times: Int { count.withLock { $0 } }
    func ask() -> Bool {
        count.withLock { $0 += 1 }
        return true
    }
}

/// The phone's contacts, answering as told.
final class SetupPhoneContactsDouble: Sendable {
    struct Held { var asked = 0, off: [SetupItem] = [], saved: [SetupItem] = [] }
    let allows: Bool
    let stuck: [String]
    private let held = Mutex(Held())
    var asked: Int { held.withLock { $0.asked } }
    var off: [SetupItem] { held.withLock { $0.off } }
    var saved: [SetupItem] { held.withLock { $0.saved } }

    init(allows: Bool, stuck: [String] = []) {
        self.allows = allows
        self.stuck = stuck
    }

    var setup: SetupPhoneContacts {
        SetupPhoneContacts(
            saving: { came in
                self.held.withLock { $0.saved += came }
                return came
            },
            ask: {
                self.held.withLock { $0.asked += 1 }
                return self.allows
            },
            turnOff: { items in
                let off = items.filter { !self.stuck.contains($0.label) }
                self.held.withLock { $0.off += off }
                return off
            })
    }
}
