// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightHandover

/// Writes the handover file the Go engine's test opens (engine/services/setup,
/// `TestASwiftWrittenHandoverFileIsBroughtIn`), as today's handover seals it: run once with
/// `OUTWRIGHT_HANDOVER_FIXTURE` set to the folder to write `swift-handover.outwright-setup` and its
/// passphrase (`swift-handover.passphrase`) into. Synthetic `example.org` data only.
@Suite struct HandoverFixtureWriter {
    static let folder = ProcessInfo.processInfo.environment["OUTWRIGHT_HANDOVER_FIXTURE"]

    @Test(.enabled(if: folder != nil)) func writeTheGoFixture() throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder))
        let phone = try OldPhone()
        let pat = try phone.account(
            "pat@example.org", id: try #require(UUID(uuidString: "6F1C2E4A-8B3D-4C5E-9F20-1A2B3C4D5E6F")),
            signature: "Pat\nexample.org")
        try phone.notices(pat)
        try phone.subscription(
            "Holidays", key: try #require(UUID(uuidString: "6F1D3C0E-8B2A-4D7E-9A51-2C4B7E0F1A33")),
            address: "https://cal.example.org/s3cret/holidays.ics")
        let read = try #require(try phone.handover().readOldSetup())
        try read.file.write(to: folder.appendingPathComponent("swift-handover.outwright-setup"))
        try Data(read.passphrase.utf8).write(to: folder.appendingPathComponent("swift-handover.passphrase"))
    }
}
