// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

@testable import OutwrightUI

/// Where a test's faults go: each kept, in order; `reaches` says whether a fault goes to us.
@MainActor final class RecordedFaults: FaultSending {
    private(set) var faults: [Fault] = []
    var reaches = true

    func send(_ fault: Fault) -> Bool {
        faults.append(fault)
        return reaches
    }

    func goes(_ kind: String) -> Bool { reaches }
}
