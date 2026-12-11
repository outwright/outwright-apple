// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI
import Testing

@testable import OutwrightUI

@MainActor private final class StubScreens: ProtectionUI {
    let protection: String
    init(_ raw: String) { protection = raw }
    func compose(
        recipients: [MailAddress], account: EngineAccount, original: OriginalProtection?, ownerLock: Bool?,
        ownerSign: Bool?
    ) async -> ComposeProtection { ComposeProtection(lockOn: false, mustAsk: false, recipients: [:]) }
    func keyImporter(for address: String, account: EngineAccount?, changed: @escaping ProtectionChanged) -> AnyView { AnyView(EmptyView()) }
    func readingMarks(
        _ found: MessageProtection, sender: MailAddress, reverify: @escaping @MainActor () async -> Void
    ) -> AnyView { AnyView(EmptyView()) }
    func personSection(for address: String, changed: @escaping ProtectionChanged) -> AnyView { AnyView(EmptyView()) }
    func accountSetup(for account: EngineAccount, changed: @escaping ProtectionChanged) -> AnyView? { nil }
}

@MainActor @Suite struct ModulesTests {
    @Test func screensForIDPicksMatchingAndNilPicksFirst() {
        let a = StubScreens("a")
        let b = StubScreens("b")
        var modules = Modules()
        modules.protectionScreens = [a, b]
        #expect(modules.screens(for: "b") === b)
        #expect(modules.screens(for: nil) === a)
        #expect(modules.screens(for: "c") == nil)
        #expect(Modules().screens(for: nil) == nil)
    }
}
