// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// What the mail list shows with no rows, the same on the iPhone and the Mac: why it is empty, so
/// the owner sees what to do.
@MainActor @Suite struct MailListEmptyTests {
    private func inbox(_ world: MailWorld, focused: Bool = true) async throws -> InboxModel {
        let defaults = try #require(UserDefaults(suiteName: "empty-\(UUID().uuidString)"))
        defaults.set(focused, forKey: SettingsKeys.focusedInbox)
        let model = InboxModel(app: world.app, scope: .allAccounts, defaults: defaults)
        await model.settled()
        return model
    }

    @Test func aListWithRowsShowsNoEmptyState() async throws {
        let world = try await MailWorld.make { engine in
            let anna = await engine.addAccount("anna@example.org")
            await engine.add(anna, focus: .focused)
        }
        let model = try await inbox(world)
        #expect(model.emptyState == nil)
    }

    @Test func aFilterThatMatchesNothingOffersToClearIt() async throws {
        let world = try await MailWorld.make { engine in
            let anna = await engine.addAccount("anna@example.org")
            await engine.add(anna, focus: .focused)
        }
        let model = try await inbox(world)
        model.filter = .flagged
        await model.settled()
        #expect(model.emptyState == .filtered)
    }

    @Test func noAccountAsksForOne() async throws {
        let world = try await MailWorld.make { _ in }
        let model = try await inbox(world)
        #expect(model.emptyState == .noAccount)
    }

    @Test func anAccountsFirstSyncIsWaitedFor() async throws {
        let world = try await MailWorld.make { engine in
            let anna = await engine.addAccount("anna@example.org")
            await engine.changeAccounts { $0.change(anna) { $0.state = nil } }
        }
        let model = try await inbox(world)
        #expect(model.emptyState == .gettingMail)
    }

    @Test func anEmptyFocusedPointsToOther() async throws {
        let world = try await MailWorld.make { engine in
            let anna = await engine.addAccount("anna@example.org")
            await engine.add(anna, focus: .other)
        }
        let model = try await inbox(world)
        #expect(model.emptyState == .nothingInFocused)
        model.inboxClass = .other
        await model.settled()
        #expect(model.emptyState == nil)
    }

    @Test func anEmptyOtherOrFolderHasNoMail() async throws {
        let world = try await MailWorld.make { engine in
            let anna = await engine.addAccount("anna@example.org")
            await engine.add(anna, focus: .focused)
        }
        let model = try await inbox(world)
        model.inboxClass = .other
        await model.settled()
        #expect(model.emptyState == .noMail)
        let unsorted = try await inbox(world, focused: false)
        #expect(unsorted.emptyState == nil, "with Focused off, everything is listed")
    }
}
