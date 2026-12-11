// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// The phone export's records file of random bytes, as a damaged disk may leave it.
@Suite struct PhoneExportRecordsFuzzTests {
    /// A records file of any bytes reads as no records and never traps; the records written after
    /// it read back.
    @Test func aRecordsFileOfAnyBytesReadsWithoutTrapping() throws {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let bytes = Data((0..<Int.random(in: 0...2000, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            let file = FileManager.default.temporaryDirectory.appending(path: "phone-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            try bytes.write(to: file)
            let records = PhoneExportRecords(file: file)
            #expect(!records.saves("anna@example.org"))
            #expect(records.exports("anna@example.org").isEmpty)
            records.setSaves(true, "anna@example.org")
            #expect(PhoneExportRecords(file: file).saves("anna@example.org"))
        }
    }
}
