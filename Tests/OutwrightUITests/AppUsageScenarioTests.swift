// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Testing

@testable import OutwrightUI

private let notesFile = """
    # Release notes: iPhone and iPad

    ## Unreleased

    - Not out yet.

    ## 0.2.4 (2026-12-01)

    A note from us.

    - Change.

    ## 0.2.3 (2026-11-21)

    - Older change.

    ## 0.2.2 (2026-11-20)

    Only a message.

    ## 0.2.1 (2026-11-19)

    """

private final class Marker {}

@MainActor private final class Prompt: LaunchPrompt {
    let id = "test.prompt"
    var wanting = true
    var reading: Task<Void, Never>?
    private(set) var asked: [LaunchFacts] = []
    private(set) var settled: [LaunchFacts] = []

    func settle(_ facts: LaunchFacts) -> Task<Void, Never>? {
        settled.append(facts)
        return reading
    }

    func wants(_ facts: LaunchFacts) -> Bool {
        asked.append(facts)
        return wanting
    }

    func content(app: AppModel, close: @escaping () -> Void) -> AnyView { AnyView(EmptyView()) }
}

@MainActor private final class ConsentSpy: UsagePresentation {
    var needsConsent = true
    func consentPage() -> AnyView { AnyView(EmptyView()) }
    func section() -> AnyView { AnyView(EmptyView()) }
    func declined() { needsConsent = false }
}

/// What the usage reporter hears, as the tests see it.
@MainActor final class UsageSpy: UsageFeed {
    var phases: [Bool] = []
    var signals: [UsageSignal] = []
    var refreshes = 0
    func mailRefreshed() { refreshes += 1 }
    func foreground(_ active: Bool) { phases.append(active) }
    func record(_ signal: UsageSignal) { signals.append(signal) }
}

/// What the owner is shown at a launch and when: the release notes since the last launch, a
/// prompt a module asks to show, the usage consent, and what the usage reporter is told.
@MainActor @Suite struct AppUsageScenarioTests {
    private func account() -> EngineAccount {
        EngineAccount(
            id: "a1", name: "Example", senderName: "Ann Example", initials: "", address: "ann@example.org",
            provider: "standard", sync: AccountSync(state: nil, pending: 0))
    }

    private func versions(_ screen: WhatsNewScreen?) -> [String] {
        guard case .notes(let list) = screen else { return [] }
        return list.map(\.name)
    }

    /// An app in the front with its first screen shown, and the notes file above.
    private func app(
        _ defaults: UserDefaults, accounts: [EngineAccount]?, lastSeen: String? = nil, running: String = "0.2.4"
    ) -> AppModel {
        let app = AppModel()
        app.usage.whatsNewState.defaults = defaults
        app.usage.whatsNewState.running = running
        app.usage.whatsNewState.read = { () throws(ReleaseNotesError) in try ReleaseNotes.read(notesFile) }
        if let lastSeen { defaults.set(lastSeen, forKey: SettingsKeys.whatsNewSeen) }
        app.usage.foreground(true)
        app.usage.rootShown()
        if let accounts {
            app.heldAccounts = accounts
            app.engineAccountsRead = true
        }
        return app
    }

    @Test(.scenario) func whatIsNewAndWhatIsAsked() async throws {
        let defaults = freshDefaults()
        func seen() -> String? { defaults.string(forKey: SettingsKeys.whatsNewSeen) }

        try await step("a first install is never shown the notes, only records them; an upgrade waits out any setup, and notes since the last seen are listed newest first") {
            let installed = freshDefaults()
            let first = app(installed, accounts: [])
            first.isAddingAccount = true
            first.usage.considerWhatsNew()
            #expect(installed.string(forKey: SettingsKeys.whatsNewSeen) == "0.2.4", "recorded at once")
            first.heldAccounts = [account()]
            first.isAddingAccount = false
            first.usage.foreground(false)
            first.usage.foreground(true)
            first.usage.considerWhatsNew()
            #expect(first.usage.whatsNew == nil)

            let upgraded = app(freshDefaults(), accounts: [account()], lastSeen: "0.2.2")
            let pairing = UUID()
            upgraded.setup.setupScreen(pairing, isOpen: true)
            upgraded.usage.considerWhatsNew()
            #expect(upgraded.usage.whatsNew == nil, "not over a pairing")
            upgraded.setup.setupScreen(pairing, isOpen: false)
            upgraded.usage.considerWhatsNew()
            #expect(upgraded.usage.whatsNew == nil, "nor as soon as it ends")
            upgraded.usage.foreground(false)
            upgraded.usage.foreground(true)
            upgraded.usage.considerWhatsNew()
            #expect(versions(upgraded.usage.whatsNew) == ["0.2.4", "0.2.3"])
            let skipped = app(defaults, accounts: [account()], lastSeen: "0.2.2")
            skipped.usage.considerWhatsNew()
            #expect(versions(skipped.usage.whatsNew) == ["0.2.4", "0.2.3"])
            skipped.usage.whatsNewDismissed()
            #expect(skipped.usage.whatsNew == nil && seen() == "0.2.4")
            skipped.usage.considerWhatsNew()
            #expect(skipped.usage.whatsNew == nil, "once for a version")
            let same = app(defaults, accounts: [account()])
            same.usage.considerWhatsNew()
            #expect(same.usage.whatsNew == nil, "a new start of the same version")
        }
        try await step("notes wait for a sheet and for the usage consent, a reminder closes them, and a broken file or a hook off shows nothing") {
            let waiting = app(freshDefaults(), accounts: [account()], lastSeen: "0.2.2")
            let sheet = UUID()
            waiting.localSheet(sheet, isOpen: true)
            waiting.usage.considerWhatsNew()
            #expect(waiting.usage.whatsNew == nil)
            waiting.localSheet(sheet, isOpen: false)
            #expect(!versions(waiting.usage.whatsNew).isEmpty)
            let event = EventRequest(event: "e1", occurrence: nil)
            waiting.showEvent(event)
            #expect(waiting.usage.whatsNew == nil && waiting.eventToShow == nil && waiting.pendingEvent == event)

            let consent = app(freshDefaults(), accounts: [account()], lastSeen: "0.2.2")
            let spy = ConsentSpy()
            consent.modules.usagePresentation = spy
            consent.usage.considerWhatsNew()
            #expect(consent.usage.whatsNew == nil)
            spy.needsConsent = false
            consent.usage.considerWhatsNew()
            #expect(!versions(consent.usage.whatsNew).isEmpty)

            let broken = freshDefaults()
            let unreadable = app(broken, accounts: [account()], lastSeen: "0.2.2")
            unreadable.usage.whatsNewState.read = { () throws(ReleaseNotesError) in throw ReleaseNotesError.missing }
            unreadable.usage.considerWhatsNew()
            #expect(unreadable.usage.whatsNew == nil)
            #expect(broken.string(forKey: SettingsKeys.whatsNewSeen) == "0.2.4")
            let off = freshDefaults()
            let disabled = app(off, accounts: [account()], lastSeen: "0.2.2")
            disabled.usage.whatsNewState.enabled = false
            disabled.usage.considerWhatsNew()
            #expect(disabled.usage.whatsNew == nil && off.string(forKey: SettingsKeys.whatsNewSeen) == "0.2.2")
        }
        try await step("opening the notes again shows what the launch showed, for a release and for a local build") {
            for (running, lastSeen) in [("0.2.4", "0.2.3"), ("0.2.4-ba1bd03", "0.2.4"), ("0.2.4-ba1bd03", "0.2.3")] {
                let model = app(freshDefaults(), accounts: [account()], lastSeen: lastSeen, running: running)
                model.usage.considerWhatsNew()
                let launched = model.usage.whatsNew
                #expect(launched != nil, "\(running) after \(lastSeen)")
                model.usage.whatsNewDismissed()
                model.usage.showWhatsNew()
                #expect(model.usage.whatsNew == launched, "\(running) after \(lastSeen)")
            }
        }
        try await step("the decision follows the last seen version, the running one and whether there are accounts") {
            func decide(_ text: String = notesFile, lastSeen: String?, running: String = "0.2.4", hasAccounts: Bool = true)
                throws -> (screen: WhatsNewScreen?, record: Bool) {
                WhatsNewDecision.decide(
                    notes: try ReleaseNotes.read(text),
                    WhatsNewSituation(lastSeen: lastSeen, running: running, hasAccounts: hasAccounts))
            }
            let none = try decide(lastSeen: nil, hasAccounts: false)
            #expect(none.screen == nil && !none.record)
            let new = try decide(lastSeen: nil)
            #expect(versions(new.screen) == ["0.2.4"] && new.record)
            #expect(try versions(decide(lastSeen: "0.2.1").screen) == ["0.2.4", "0.2.3", "0.2.2"])
            let quiet = try decide(lastSeen: "0.2.0", running: "0.2.1")
            #expect(quiet.screen == nil && quiet.record)
            for older in ["0.2.4", "0.2.5"] {
                let same = try decide(lastSeen: older)
                #expect(same.screen == nil && !same.record)
            }
            let unreleased = try decide("## Unreleased\n\n- A change.\n", lastSeen: nil, running: "0.3.0")
            #expect(unreleased.screen == nil && unreleased.record)
            let local = try decide(lastSeen: "0.2.4", running: "0.2.4-ba1bd03")
            #expect(versions(local.screen) == ["0.2.4-ba1bd03", "0.2.4"] && local.record)
            let again = try decide(lastSeen: "0.2.4-ba1bd03", running: "0.2.4-ba1bd03")
            #expect(again.screen == nil && !again.record)
            #expect(try versions(decide(lastSeen: "0.2.4-ba1bd03", running: "0.2.4-c0ffee1-dirty").screen) == ["0.2.4-c0ffee1-dirty", "0.2.4"])
            #expect(try versions(decide(lastSeen: "0.2.2", running: "0.2.4-ba1bd03").screen) == ["0.2.4-ba1bd03", "0.2.4", "0.2.3"])
            #expect(try versions(decide("## Unreleased\n\n## 0.2.4\n\n- Change.\n", lastSeen: "0.2.4", running: "0.2.4-ba1bd03").screen) == ["0.2.4"])
            #expect(try versions(decide(lastSeen: "0.2.3").screen) == ["0.2.4"], "a release never shows Unreleased")
        }
        try await step("a launch prompt is settled once a run before the notes record, waits for the notes, the accounts and any sheet, and is asked once") {
            let prompt = Prompt()
            let stored = freshDefaults()
            let model = app(stored, accounts: [account()], lastSeen: "0.2.2")
            model.modules.launchPrompts = [prompt]
            model.usage.considerWhatsNew()
            #expect(model.usage.whatsNew != nil && model.usage.launchPrompt == nil && prompt.asked.isEmpty)
            #expect(prompt.settled == [LaunchFacts(lastSeen: "0.2.2", hasAccounts: true, mac: false)])
            model.usage.whatsNewDismissed()
            #expect(model.usage.launchPrompt?.id == "test.prompt" && model.isPresenting)
            model.usage.launchPromptClosed()
            #expect(model.usage.launchPrompt == nil && !model.isPresenting)
            model.usage.considerWhatsNew()
            #expect(prompt.settled.count == 1, "once a run")

            let quiet = Prompt()
            quiet.wanting = false
            let asked = app(freshDefaults(), accounts: [account()], lastSeen: "0.2.4")
            asked.modules.launchPrompts = [quiet]
            asked.usage.considerWhatsNew()
            asked.usage.considerLaunchPrompt()
            quiet.wanting = true
            asked.usage.considerLaunchPrompt()
            #expect(quiet.asked.count == 1 && asked.usage.launchPrompt == nil)

            let early = Prompt()
            let unread = app(freshDefaults(), accounts: [account()], lastSeen: "0.2.4")
            unread.engineAccountsRead = false
            unread.modules.launchPrompts = [early]
            unread.usage.considerWhatsNew()
            unread.usage.considerLaunchPrompt()
            #expect(early.settled.isEmpty && early.asked.isEmpty)
            unread.engineAccountsRead = true
            unread.usage.considerWhatsNew()
            #expect(early.asked.count == 1)

            let blocked = Prompt()
            let covered = app(freshDefaults(), accounts: [account()], lastSeen: "0.2.4")
            covered.modules.launchPrompts = [blocked]
            let sheet = UUID()
            covered.localSheet(sheet, isOpen: true)
            covered.usage.considerWhatsNew()
            #expect(covered.usage.launchPrompt == nil)
            covered.localSheet(sheet, isOpen: false)
            #expect(covered.usage.launchPrompt?.id == "test.prompt")
            let event = EventRequest(event: "e1", occurrence: nil)
            covered.showEvent(event)
            #expect(covered.usage.launchPrompt == nil && covered.pendingEvent == event)
            covered.usage.considerLaunchPrompt()
            #expect(covered.usage.launchPrompt == nil)
        }
        try await step("a prompt waits for what its settle reads, is told the Mac, and is off when the notes are off") {
            let prompt = Prompt()
            let (gate, open) = AsyncStream<Void>.makeStream()
            prompt.reading = Task { for await _ in gate { return } }
            prompt.wanting = false
            let model = app(freshDefaults(), accounts: [account()], lastSeen: "0.2.4")
            model.modules.launchPrompts = [prompt]
            model.usage.considerWhatsNew()
            #expect(prompt.asked.isEmpty && model.usage.launchPrompt == nil)
            prompt.wanting = true
            open.yield()
            open.finish()
            await model.usage.launchPromptState.preparation?.value
            #expect(prompt.asked.count == 1 && model.usage.launchPrompt?.id == "test.prompt")

            let mac = Prompt()
            let onMac = app(freshDefaults(), accounts: [account()], lastSeen: "0.2.4")
            onMac.capabilities = .mac
            onMac.modules.launchPrompts = [mac]
            onMac.usage.considerWhatsNew()
            #expect(mac.asked.map(\.mac) == [true])

            let off = Prompt()
            let disabled = app(freshDefaults(), accounts: [account()], lastSeen: "0.2.4")
            disabled.modules.launchPrompts = [off]
            disabled.usage.whatsNewState.enabled = false
            disabled.usage.considerWhatsNew()
            disabled.usage.considerLaunchPrompt()
            #expect(off.asked.isEmpty && disabled.usage.launchPrompt == nil)
        }
    }

    @Test(.scenario) func theUsageReporterAndItsConsent() async throws {
        let usage = UsageSpy()
        var anna = ""
        let world = try await MailWorld.make(prepare: { $0.modules.usage = usage }) { mail in
            anna = await mail.addAccount("anna@example.org")
        }
        defer { world.close() }
        let account = anna
        let app = world.app
        func synced() async {
            await world.engine.broadcast("sync", .object(["account": .string(account), "state": .string("synced"), "pending": .number(0)]))
        }

        try await step("the foreground is told once for each change, the launch, first screen and each section once the app is in front") {
            app.selectedTab = .contacts
            #expect(usage.signals.isEmpty)
            app.selectedTab = .mail
            app.usage.foreground(true)
            app.usage.foreground(true)
            app.usage.foreground(false)
            app.usage.foreground(true)
            #expect(usage.phases == [true, false, true])
            #expect(usage.signals.first == .launchStarted)
            app.usage.rootShown()
            #expect(usage.signals.suffix(2) == [.firstScreenShown, .screen(.mail)])
            app.selectedTab = .calendar
            app.selectedTab = .calendar
            app.usage.foreground(false)
            app.usage.foreground(true)
            #expect(usage.signals.suffix(2) == [.screen(.calendar), .screen(.calendar)], "back in front the section is counted again")
        }
        try await step("each mail refresh is told once") {
            await synced()
            try await waitUntil("refreshed") { usage.refreshes == 1 }
        }
        try await step("consent waits for sheets, a sign-in, the upgrade and the first account, and dismissal declines unless something else closed it") {
            let model = AppModel()
            model.modules.usage = UsageSpy()
            let presentation = ConsentSpy()
            model.modules.usagePresentation = presentation
            model.usage.foreground(true)
            model.isShowingSettings = true
            model.usage.rootShown()
            #expect(!model.usage.canPresentConsent)
            model.isShowingSettings = false
            model.signingIn.insert("a1")
            #expect(!model.usage.canPresentConsent)
            model.signingIn = []
            model.handover.screen = .moving
            #expect(!model.usage.canPresentConsent)
            model.handover.screen = nil
            model.handover.pending = true
            #expect(!model.usage.canPresentConsent)
            model.handover.pending = false
            model.isAddingAccount = true
            #expect(!model.usage.canPresentConsent)
            model.isAddingAccount = false
            #expect(!model.usage.canPresentConsent, "not in the stretch of use setup ended in")
            model.usage.foreground(false)
            model.usage.foreground(true)
            #expect(model.usage.canPresentConsent)
            let pairing = UUID()
            model.setup.setupScreen(pairing, isOpen: true)
            #expect(!model.usage.canPresentConsent, "not over a pairing")
            model.usage.foreground(false)
            model.usage.foreground(true)
            #expect(!model.usage.canPresentConsent, "back in front mid-pairing")
            model.setup.setupScreen(pairing, isOpen: false)
            #expect(!model.usage.canPresentConsent, "nor as soon as it ends")
            model.usage.foreground(false)
            model.usage.foreground(true)
            #expect(model.usage.canPresentConsent)
            model.setup.firstRunHeld = true
            #expect(!model.usage.canPresentConsent, "the first run is held")
            model.setup.firstRunHeld = false
            model.usage.foreground(false)
            model.usage.foreground(true)
            #expect(model.usage.canPresentConsent)
            model.signingIn.insert("a1")
            model.usage.consentDismissed()
            #expect(presentation.needsConsent, "a sign-in closing it is no decline")
            model.signingIn = []
            model.usage.consentDismissed()
            #expect(!presentation.needsConsent && !model.usage.canPresentConsent)
        }
        try await step("quitting closes the consent without declining, a sync meanwhile does not bring it back, and an abandoned quit does") {
            let model = AppModel()
            let presentation = ConsentSpy()
            model.modules.usagePresentation = presentation
            model.usage.foreground(true)
            model.usage.rootShown()
            #expect(model.usage.canPresentConsent)
            model.closeSheetsForQuit()
            #expect(!model.usage.canPresentConsent)
            model.usage.consentDismissed()
            #expect(presentation.needsConsent)
            model.usage.mailRefreshed()
            #expect(!model.usage.canPresentConsent)
            model.quitAbandoned()
            #expect(model.usage.canPresentConsent)
        }
    }
}
