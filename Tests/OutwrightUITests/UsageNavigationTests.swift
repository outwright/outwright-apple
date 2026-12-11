// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Testing

@testable import OutwrightUI

@MainActor final class UsageSpy: UsageFeed {
    var phases: [Bool] = []
    var signals: [UsageSignal] = []
    var engines: [String] = []
    var refreshes = 0
    var accounts: [[EngineAccountDetails]] = []
    var wantsSoftware = false
    var software: [String: EngineServerSoftware] = [:]
    /// How many softwares were heard when each refresh came.
    var softwareAtRefresh: [Int] = []
    func mailRefreshed() {
        refreshes += 1
        softwareAtRefresh.append(software.count)
    }
    func softwareFound(_ software: EngineServerSoftware, account: String) { self.software[account] = software }
    func accountsChanged(_ accounts: [EngineAccountDetails]) { self.accounts.append(accounts) }
    func foreground(_ active: Bool) { phases.append(active) }
    func record(_ signal: UsageSignal) { signals.append(signal) }
    func engineStarted(version: String) { engines.append(version) }
}

@MainActor private final class ConsentSpy: UsagePresentation {
    var needsConsent = true
    func consentPage() -> AnyView { AnyView(EmptyView()) }
    func section() -> AnyView { AnyView(EmptyView()) }
    func declined() { needsConsent = false }
}

@MainActor @Suite struct UsageNavigationTests {
    private func fixture() throws -> (AppModel, UsageSpy) {
        let app = AppModel()
        let usage = UsageSpy()
        app.modules.usage = usage
        return (app, usage)
    }

    @Test func foregroundPhasesReachTheReporterOnce() throws {
        let (app, usage) = try fixture()
        app.usage.foreground(true)
        app.usage.foreground(true)
        app.usage.foreground(false)
        app.usage.foreground(true)
        #expect(usage.phases == [true, false, true])
    }

    @Test func theLaunchTheFirstScreenAndEachSectionAreCountedOnceTheAppIsInFront() throws {
        let (app, usage) = try fixture()
        app.selectedTab = .contacts
        #expect(usage.signals.isEmpty, "nothing counts before the app is in front and its first screen shows")
        app.selectedTab = .mail
        app.usage.foreground(true)
        #expect(usage.signals == [.launchStarted])
        app.usage.rootShown()
        #expect(usage.signals == [.launchStarted, .firstScreenShown, .screen(.mail)])
        app.selectedTab = .calendar
        app.selectedTab = .calendar
        app.usage.foreground(false)
        // Coming back to the front shows the section again; the reporter counts it once.
        app.usage.foreground(true)
        #expect(usage.signals == [
            .launchStarted, .firstScreenShown, .screen(.mail), .screen(.calendar), .screen(.calendar)])
    }

    @Test func consentWaitsForSheetsAndSignInAndDismissalDeclines() throws {
        let (app, _) = try fixture()
        let presentation = ConsentSpy()
        app.modules.usagePresentation = presentation
        app.usage.foreground(true)
        app.isShowingSettings = true
        app.usage.rootShown()
        #expect(!app.usage.canPresentConsent)
        app.isShowingSettings = false
        app.signingIn.insert("a1")
        #expect(!app.usage.canPresentConsent)
        app.signingIn = []
        #expect(app.usage.canPresentConsent)
        app.usage.consentDismissed()
        #expect(!presentation.needsConsent)
        #expect(!app.usage.canPresentConsent)
    }

    /// The usage question never comes with an upgrade: not over its screen, not while it is still
    /// handing over, and not over the first account being added.
    @Test func consentWaitsForTheUpgradeAndTheFirstAccount() throws {
        let (app, _) = try fixture()
        let presentation = ConsentSpy()
        app.modules.usagePresentation = presentation
        app.usage.foreground(true)
        app.usage.rootShown()
        app.handover.screen = .moving
        #expect(!app.usage.canPresentConsent)
        app.handover.screen = nil
        app.handover.pending = true
        #expect(!app.usage.canPresentConsent)
        app.handover.pending = false
        app.isAddingAccount = true
        #expect(!app.usage.canPresentConsent)
        app.isAddingAccount = false
        #expect(app.usage.canPresentConsent)
    }

    /// Quit on the Mac takes the question down without answering it: it is no decline, and it does
    /// not open again while the app quits, whatever syncs meanwhile; a quit the system refused brings it back.
    @Test func quitClosesTheConsentWithoutDecliningIt() throws {
        let (app, _) = try fixture()
        let presentation = ConsentSpy()
        app.modules.usagePresentation = presentation
        app.usage.foreground(true)
        app.usage.rootShown()
        #expect(app.usage.canPresentConsent)
        app.closeSheetsForQuit()
        #expect(!app.usage.canPresentConsent)
        app.usage.consentDismissed()
        #expect(presentation.needsConsent)
        app.usage.mailRefreshed()
        #expect(!app.usage.canPresentConsent, "a sync during the quit does not bring the sheet back")
        app.quitAbandoned()
        #expect(app.usage.canPresentConsent)
    }

    @Test func dismissalCausedBySignInDoesNotDecline() throws {
        let (app, _) = try fixture()
        let presentation = ConsentSpy()
        app.modules.usagePresentation = presentation
        app.usage.foreground(true)
        app.usage.rootShown()
        #expect(app.usage.canPresentConsent)
        app.signingIn.insert("a1")
        app.usage.consentDismissed()
        #expect(presentation.needsConsent)
    }

    /// The feed hears the accounts with their servers (`accounts.get`) while the app is in front,
    /// and each mail sync the engine tells ended well.
    @Test func theFeedHearsTheAccountsAndEachMailRefresh() async throws {
        let usage = UsageSpy()
        var anna = ""
        let prepare: (AppModel) -> Void = { $0.modules.usage = usage }
        let world = try await MailWorld.make(prepare: prepare) { mail in
            anna = await mail.addAccount("anna@example.org")
        }
        #expect(usage.accounts.isEmpty, "nothing before the app is in front")
        world.app.usage.foreground(true)
        #expect(usage.accounts.last?.map(\.imap.host) == ["imap.example.org"])
        await world.engine.broadcast(
            "sync", .object(["account": .string(anna), "state": .string("synced"), "pending": .number(0)]))
        try await waitUntil { usage.refreshes == 1 }
        #expect(usage.refreshes == 1)
    }

    /// With the owner's consent, the feed hears what each account's servers say they run
    /// (`accounts.software`) before the mail refresh that sends the day's snapshot, as main read
    /// it on the sync's own connection.
    @Test func withConsentTheFeedHearsTheServersSoftwareBeforeTheRefresh() async throws {
        let usage = UsageSpy()
        usage.wantsSoftware = true
        var anna = ""
        let prepare: (AppModel) -> Void = { $0.modules.usage = usage }
        let world = try await MailWorld.make(prepare: prepare) { mail in
            let id = await mail.addAccount("anna@example.org")
            anna = id
            await mail.changeAccounts { $0.software[id] = ("Dovecot", "2.4.1") }
            await mail.hold("accounts.software")
        }
        world.app.usage.foreground(true)
        await world.engine.broadcast(
            "sync", .object(["account": .string(anna), "state": .string("synced"), "pending": .number(0)]))
        try await world.mail.whenHeld("accounts.software")
        // The app has taken the sync's end while the servers are still being asked: no refresh yet.
        try await waitUntil("the sync's end taken") { world.app.engineAccounts.first?.sync.state == .synced }
        #expect(usage.refreshes == 0)
        await world.mail.release("accounts.software")
        try await waitUntil { usage.refreshes == 1 }
        #expect(usage.software[anna]?.mail == EngineSoftware(name: "Dovecot", version: "2.4.1"))
        #expect(usage.softwareAtRefresh == [1])
        #expect(await world.commands("accounts.software").map { $0.params["account"] } == [anna])
    }

    /// An answer given while the engine asks the servers (`checking`: what it kept from before,
    /// nothing after an update) is asked again until they have answered, and the feed hears their
    /// answer before the refresh; otherwise a run of the app would report them unknown throughout.
    @Test func anAnswerWhileTheServersAreAskedIsAskedAgain() async throws {
        let usage = UsageSpy()
        usage.wantsSoftware = true
        var anna = ""
        let prepare: (AppModel) -> Void = {
            $0.modules.usage = usage
            $0.usage.softwareRecheck = .zero
        }
        let world = try await MailWorld.make(prepare: prepare) { mail in
            let id = await mail.addAccount("anna@example.org")
            anna = id
            await mail.changeAccounts {
                $0.software[id] = ("Stalwart", "1.0.0")
                $0.softwareChecking[id] = 2
            }
        }
        world.app.usage.foreground(true)
        await world.engine.broadcast(
            "sync", .object(["account": .string(anna), "state": .string("synced"), "pending": .number(0)]))
        try await waitUntil { usage.refreshes == 1 }
        #expect(usage.software[anna]?.mail == EngineSoftware(name: "Stalwart", version: "1.0.0"))
        #expect(usage.softwareAtRefresh == [1])
        #expect(await world.commands("accounts.software").count == 3)
    }

    /// Each account is asked at once, not after the one before it has been answered: the engine's
    /// check of an account starts with its first ask, so asking in turn would hold every later
    /// account back by each earlier one's check.
    @Test func everyAccountIsAskedAtOnce() async throws {
        let usage = UsageSpy()
        usage.wantsSoftware = true
        var ids: [String] = []
        let prepare: (AppModel) -> Void = {
            $0.modules.usage = usage
            $0.usage.softwareRecheck = .milliseconds(50)
        }
        let world = try await MailWorld.make(prepare: prepare) { mail in
            for address in ["anna@example.org", "bob@example.org"] {
                let id = await mail.addAccount(address)
                ids.append(id)
                await mail.changeAccounts {
                    $0.software[id] = ("Stalwart", "1.0.0")
                    $0.softwareChecking[id] = 1
                }
            }
        }
        // Both first asks come while neither is answered: asked in turn, the second would wait for ever.
        await world.mail.hold("accounts.software", times: 2)
        world.app.usage.foreground(true)
        try await world.until("both accounts asked") { await world.commands("accounts.software").count == 2 }
        await world.mail.release("accounts.software")
        await world.app.usage.software?.value
        let asked = await world.commands("accounts.software").compactMap { $0.params["account"] }
        #expect(asked.count == 4)
        #expect(Set(asked.prefix(2)) == Set(ids))
        #expect(ids.allSatisfy { usage.software[$0]?.mail == EngineSoftware(name: "Stalwart", version: "1.0.0") })
    }

    /// Without consent no server is asked what it runs.
    @Test func withoutConsentNoServerIsAskedWhatItRuns() async throws {
        let usage = UsageSpy()
        var anna = ""
        let prepare: (AppModel) -> Void = { $0.modules.usage = usage }
        let world = try await MailWorld.make(prepare: prepare) { mail in
            anna = await mail.addAccount("anna@example.org")
        }
        world.app.usage.foreground(true)
        await world.engine.broadcast(
            "sync", .object(["account": .string(anna), "state": .string("synced"), "pending": .number(0)]))
        // The refresh comes after the asks it would wait for: none was made.
        try await waitUntil { usage.refreshes == 1 }
        #expect(usage.refreshes == 1)
        #expect(await world.commands("accounts.software").isEmpty)
    }

    /// A server that could not be asked what it runs is asked again the next time the accounts are
    /// fed (main asked on every new connection), not left unknown for good.
    @Test func aFailedAskIsAskedAgain() async throws {
        let usage = UsageSpy()
        usage.wantsSoftware = true
        var anna = ""
        let prepare: (AppModel) -> Void = { $0.modules.usage = usage }
        let world = try await MailWorld.make(prepare: prepare) { mail in
            let id = await mail.addAccount("anna@example.org")
            anna = id
            await mail.changeAccounts {
                $0.software[id] = ("Dovecot", "2.4.1")
                $0.failing["accounts.software"] = "server_failed"
            }
        }
        world.app.usage.foreground(true)
        await world.app.usage.software?.value
        #expect(usage.software[anna] == nil)
        await world.mail.changeAccounts { $0.failing["accounts.software"] = nil }
        world.app.usage.feed()
        await world.app.usage.software?.value
        #expect(usage.software[anna]?.mail == EngineSoftware(name: "Dovecot", version: "2.4.1"))
        #expect(await world.commands("accounts.software").count == 2)
    }
}
