// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Testing

@testable import OutwrightUI

/// A section a module registers, in the group it names.
@MainActor private final class FakeSection: SettingsSection {
    let group: SettingsGroup
    init(_ group: SettingsGroup) { self.group = group }
    func section() -> AnyView { AnyView(EmptyView()) }
    var settingsGroup: SettingsGroup { group }
}

/// A module's section that names no group.
@MainActor private final class PlainSection: SettingsSection {
    func section() -> AnyView { AnyView(EmptyView()) }
}

/// The Mac's Settings window: a tab per group, on ⌘, rather than a sheet over the main window.
@MainActor @Suite struct MacSettingsTests {
    @Test func everyRegisteredSectionAppearsInASettingsTab() {
        let sections: [any SettingsSection] = [
            FakeSection(.privacy), FakeSection(.commandLine), PlainSection(), FakeSection(.advanced),
            FakeSection(.privacy),
        ]
        let tabs = MacSettingsTabs(sections: sections)
        var placed: [Int] = []
        for tab in tabs.tabs { placed += tabs.sections(in: tab) }
        // Each exactly once.
        #expect(placed.sorted() == Array(sections.indices))
        #expect(tabs.sections(in: .privacy) == [0, 4])
        #expect(tabs.sections(in: .commandLine) == [1])
        // A section that names no group goes with the general settings.
        #expect(tabs.sections(in: .general) == [2])
        #expect(tabs.tabs.contains(.privacy) && tabs.tabs.contains(.commandLine))
    }

    @Test func aTabWithNothingRegisteredOnlyShowsWhenItHasSettingsOfItsOwn() {
        let tabs = MacSettingsTabs(sections: [])
        // The open build: no statistics and no command line of a module, so no tab for them.
        #expect(!tabs.tabs.contains(.privacy))
        #expect(!tabs.tabs.contains(.commandLine))
        #expect(Set(tabs.tabs).isSuperset(of: [.general, .accounts, .notifications, .signature, .calendar, .advanced]))
    }

    @Test func theMainWindowHasNoSettingsEntryOnTheMac() {
        let app = AppModel()
        app.capabilities = .mac
        app.showSettings(account: nil)
        // Never a sheet over the main window: the Settings window is asked for instead.
        #expect(!app.isShowingSettings)
        #expect(app.settingsWindowRequests == 1)
        app.showSettings()
        #expect(app.settingsWindowRequests == 2)
        #expect(!app.isShowingSettings)
        // The phone keeps its Settings sheet.
        let phone = AppModel()
        phone.showSettings()
        #expect(phone.isShowingSettings)
        #expect(phone.settingsWindowRequests == 0)
    }

    /// Bring my setup from a message in a window of its own: its sheet is on the main window, which
    /// is asked for (opened if closed, brought to the front), so the sheet shows in front.
    @Test func bringingTheSetupAsksForTheMainWindowOnTheMac() {
        let app = AppModel()
        app.capabilities = .mac
        app.bringSetup()
        #expect(app.setup.isBringingSetup)
        #expect(app.mainWindowRequests == 1)
        // The phone has one window, the sheet's own.
        let phone = AppModel()
        phone.bringSetup()
        #expect(phone.setup.isBringingSetup)
        #expect(phone.mainWindowRequests == 0)
    }

    @Test func settingsOpenAtAnAccountOnlyWhenAskedFor() async throws {
        var account = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
        }
        world.app.capabilities = .mac
        // Account settings from the sidebar: the window opens at that account.
        world.app.showSettings(account: account)
        #expect(world.app.takeSettingsPlace() == SettingsPlace(account: account, address: nil))
        // The window closed, then Settings from the menu (⌘,), which asks for no account.
        #expect(world.app.takeSettingsPlace() == nil)
        // A banner about one of its extra addresses: the window opens at that address.
        world.app.showSettings(account: account, address: "support@example.org")
        #expect(world.app.takeSettingsPlace() == SettingsPlace(account: account, address: "support@example.org"))
    }

    @Test func settingsOpenWithNoAccountAndWithTheDaemonGone() async {
        // No daemon to reach: the engine is gone from the start, and not reached again.
        let engine = ScriptedEngine()
        await engine.close()
        let app = AppModel(client: AppModel.engineClient(engine, name: "outwright-mac"), host: FakeEngineHost())
        app.capabilities = .mac
        app.reconnectDelays = []
        await app.startEngine()
        #expect(app.engineStatus != .ready)
        app.showSettings(account: "a-gone-account")
        // The window opens at the list, every tab there to choose.
        #expect(app.settingsWindowRequests == 1)
        #expect(app.settingsAccount == nil)
        let tabs = MacSettingsTabs(sections: app.modules.settingsSections)
        #expect(Set(tabs.tabs).isSuperset(of: [.general, .accounts, .notifications, .signature, .calendar, .advanced]))
        // Nothing is pending once it closes: no sheet waits to open over the main window.
        app.openPending()
        #expect(!app.isPresenting)
    }

    @Test func aSignatureTypedInTheOpenSettingsWindowIsKeptAtQuit() async throws {
        var account = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
        }
        world.app.capabilities = .mac
        try await world.app.settings.setSignature("Anna", for: account)
        let draft = SignatureDraft(app: world.app)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SignatureSettings(app: world.app, draft: draft))
        try await world.until { draft.read != nil }
        #expect(draft.account == account)
        #expect(draft.read == "Anna")
        draft.text = "Anna, typed in Settings"
        // Quit with the window still open: nothing disappears, and the signature is kept all the same.
        world.app.closeSheetsForQuit()
        await world.app.prepareToQuit()
        #expect(await world.mail.accountsFake.settings["signature.\(account)"]?.string == "Anna, typed in Settings")
        withExtendedLifetime(window) {}
    }

    @Test func whatAScreenKeepsAsItGoesIsKeptAtQuitWhileItIsOpen() {
        var kept = 0
        let host = NSHostingView(rootView: Color.clear.keepsOnLeaving { kept += 1 })
        host.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        host.layoutSubtreeIfNeeded()
        QuitSheets.close()
        #expect(kept == 1)
        withExtendedLifetime(host) {}
    }
}
#endif
