// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI

@testable import OutwrightUI

/// A module's attention items, as the test sets them.
@MainActor final class FakeAttention: AccountAttention {
    var reports: [AttentionItem] = []
    var putRight: (@MainActor ((AttentionItem) -> Bool) -> Void)?
    func items(for accounts: [EngineAccount]) async -> [AttentionItem] { reports }
    func revisions(_ putRight: @escaping @MainActor ((AttentionItem) -> Bool) -> Void) { self.putRight = putRight }
    func explanation(of item: AttentionItem) -> AnyView? {
        item.id.hasPrefix("module.") ? AnyView(Text(verbatim: "Why")) : nil
    }
}

/// A module whose first report is held at a gate the test opens: the report that comes late is old
/// by then, and the second one is the new.
@MainActor final class GatedAttention: AccountAttention {
    let account: String
    let gate = TestGate()
    var calls = 0
    var putRight: (@MainActor ((AttentionItem) -> Bool) -> Void)?
    init(account: String) { self.account = account }
    func revisions(_ putRight: @escaping @MainActor ((AttentionItem) -> Bool) -> Void) { self.putRight = putRight }
    func items(for accounts: [EngineAccount]) async -> [AttentionItem] {
        calls += 1
        guard calls == 1 else {
            return [AttentionItem(id: "new", account: account, text: "", action: .accountSettings)]
        }
        await gate.wait()
        return [AttentionItem(id: "old", account: account, text: "", action: .accountSettings)]
    }
}

/// A provider of the build, signing in in the browser, or with an app password.
@MainActor final class FakeProvider: AccountProvider {
    let id: String
    let addTitle: String
    let addNote: String? = nil
    let addIdentifier: String
    let signInHeader = "Sign in"
    let signIn: ProviderSignIn

    init(_ id: String, signIn: ProviderSignIn = .browser) {
        self.id = id
        addTitle = id
        addIdentifier = "addAccount.\(id)"
        self.signIn = signIn
    }
}

/// A calendar feed the engine knows, for the subscription screens.
let feedAddress = "https://example.org/s3cr3t/calendar.ics"

@MainActor
func feedWorld() async throws -> MailWorld {
    try await MailWorld.make { mail in
        await mail.changeCalendar { $0.feeds[feedAddress] = SubscriptionPreview(name: "Work", events: 3) }
    }
}

/// Counts from another task.
@MainActor final class Count {
    private(set) var value = 0
    func add() { value += 1 }
}
