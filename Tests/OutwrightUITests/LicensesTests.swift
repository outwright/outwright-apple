// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// Settings' Licences reads its texts from the module's bundle; which modules must be there is
/// the engine's test (TestEveryModuleThePhoneLinksHasItsLicenceInTheApp).
@Suite struct LicensesTests {
    @Test func theLicencesPageHasEveryTextTheBundleCarries() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/OutwrightUI/Resources/Licenses")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".txt") }
        let shown = AppLicenses.all()
        #expect(shown.count == files.count)
        #expect(shown.allSatisfy { !$0.text.isEmpty })
    }
}
