// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import SwiftUI
import Testing

@testable import OutwrightUI

/// When the app shows What's new: once per version, after the first-run screens, the running
/// version's notes to a new owner and the notes since the last seen after an update.
@MainActor @Suite struct AppModelWhatsNewTests {
    private let defaults: UserDefaults

    init() throws {
        let suite = "AppModelWhatsNewTests-\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
    }

    private func account() -> EngineAccount {
        EngineAccount(
            id: "a1", name: "Example", senderName: "Ann Example", initials: "", address: "ann@example.org",
            provider: "standard", sync: AccountSync(state: nil, pending: 0))
    }

    /// An app in front with its root on screen, the notes of the fixture, running 0.2.4.
    private func app(accounts: [EngineAccount]?, lastSeen: String? = nil) -> AppModel {
        let app = AppModel()
        app.usage.whatsNewState.defaults = defaults
        app.usage.whatsNewState.running = "0.2.4"
        app.usage.whatsNewState.read = { () throws(ReleaseNotesError) in try ReleaseNotes.read(ReleaseNotesTests.fixture) }
        if let lastSeen { defaults.set(lastSeen, forKey: SettingsKeys.whatsNewSeen) }
        app.usage.foreground(true)
        app.usage.rootShown()
        if let accounts {
            app.engineAccounts = accounts
            app.engineAccountsRead = true
        }
        return app
    }

    private var seen: String? { defaults.string(forKey: SettingsKeys.whatsNewSeen) }

    private func versions(_ screen: WhatsNewScreen?) -> [String] {
        guard case .notes(let list) = screen else { return [] }
        return list.map(\.name)
    }

    @Test func firstAccountAddedGivesNotesAfterAddAccountCloses() {
        let app = app(accounts: [])
        app.usage.considerWhatsNew()
        #expect(app.usage.whatsNew == nil)
        app.isAddingAccount = true
        app.engineAccounts = [account()]
        app.usage.considerWhatsNew()
        #expect(app.usage.whatsNew == nil, "not over Add account and its account-added screen")
        app.isAddingAccount = false
        app.usage.considerWhatsNew()
        #expect(versions(app.usage.whatsNew) == ["0.2.4"])
        app.usage.whatsNewDismissed()
        #expect(app.usage.whatsNew == nil)
        #expect(seen == "0.2.4")
    }

    @Test func setupBroughtFromAnotherDeviceGivesNotes() {
        let app = app(accounts: [])
        app.usage.considerWhatsNew()
        app.engineAccounts = [account()]
        app.usage.considerWhatsNew()
        #expect(versions(app.usage.whatsNew) == ["0.2.4"])
    }

    /// A tapped reminder closes What's new, as it closes help, and opens once it has gone.
    @Test func reminderClosesWhatsNew() {
        let app = app(accounts: [account()], lastSeen: "0.2.2")
        app.usage.considerWhatsNew()
        let event = EventRequest(event: "e1", occurrence: nil)
        app.showEvent(event)
        #expect(app.usage.whatsNew == nil)
        #expect(app.eventToShow == nil)
        #expect(app.pendingEvent == event)
    }

    /// What's new held back by a screen's own sheet goes up when that sheet closes.
    @Test func closingALocalSheetLetsItUp() {
        let app = app(accounts: [account()], lastSeen: "0.2.2")
        let sheet = UUID()
        app.localSheet(sheet, isOpen: true)
        app.usage.considerWhatsNew()
        #expect(app.usage.whatsNew == nil)
        app.localSheet(sheet, isOpen: false)
        #expect(!versions(app.usage.whatsNew).isEmpty)
    }

    @Test func accountsAtStartGetRunningNotes() {
        let app = app(accounts: [account()])
        app.usage.considerWhatsNew()
        #expect(versions(app.usage.whatsNew) == ["0.2.4"])
    }

    @Test func notesSinceLastSeen() {
        let app = app(accounts: [account()], lastSeen: "0.2.2")
        app.usage.considerWhatsNew()
        #expect(versions(app.usage.whatsNew) == ["0.2.4", "0.2.3"])
    }

    @Test func waitsForUsageConsent() {
        let app = app(accounts: [account()], lastSeen: "0.2.2")
        let consent = WhatsNewConsentSpy()
        app.modules.usagePresentation = consent
        app.usage.considerWhatsNew()
        #expect(app.usage.whatsNew == nil)
        consent.needsConsent = false
        app.usage.considerWhatsNew()
        #expect(!versions(app.usage.whatsNew).isEmpty)
    }

    @Test func shownOncePerVersion() {
        let first = app(accounts: [account()], lastSeen: "0.2.2")
        first.usage.considerWhatsNew()
        first.usage.whatsNewDismissed()
        first.usage.considerWhatsNew()
        #expect(first.usage.whatsNew == nil)
        let next = app(accounts: [account()])
        next.usage.considerWhatsNew()
        #expect(next.usage.whatsNew == nil, "a new start of the same version")
    }

    @Test func disabledByHookShowsNothing() {
        let app = app(accounts: [account()], lastSeen: "0.2.2")
        app.usage.whatsNewState.enabled = false
        app.usage.considerWhatsNew()
        #expect(app.usage.whatsNew == nil)
        #expect(seen == "0.2.2")
    }

    @Test func brokenFileShowsNothingAndRecords() {
        let app = app(accounts: [account()], lastSeen: "0.2.2")
        app.usage.whatsNewState.read = { () throws(ReleaseNotesError) in throw ReleaseNotesError.missing }
        app.usage.considerWhatsNew()
        #expect(app.usage.whatsNew == nil)
        #expect(seen == "0.2.4")
    }

    /// The Help menu and Settings show what launch showed, in a local build too.
    @Test func reopenShowsWhatLaunchShowed() {
        for (running, lastSeen) in [("0.2.4", "0.2.3"), ("0.2.4-ba1bd03", "0.2.4"), ("0.2.4-ba1bd03", "0.2.3")] {
            let app = app(accounts: [account()], lastSeen: lastSeen)
            app.usage.whatsNewState.running = running
            app.usage.considerWhatsNew()
            let launched = app.usage.whatsNew
            #expect(launched != nil, "\(running) after \(lastSeen)")
            app.usage.whatsNewDismissed()
            app.usage.showWhatsNew()
            #expect(app.usage.whatsNew == launched, "\(running) after \(lastSeen)")
        }
    }
}

@MainActor private final class WhatsNewConsentSpy: UsagePresentation {
    var needsConsent = true
    func consentPage() -> AnyView { AnyView(EmptyView()) }
    func section() -> AnyView { AnyView(EmptyView()) }
    func declined() { needsConsent = false }
}
