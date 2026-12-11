// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

@MainActor @Suite struct SetupFileAtLaunchTests {
    static func app() throws -> AppModel {
        AppModel()
    }

    static let file = FileManager.default.temporaryDirectory.appendingPathComponent("absent.outwright-setup")

    @Test func aFileOpenedAtFirstLaunchHoldsTheFirstRunScreenBack() throws {
        let app = try Self.app()
        app.setup.openSetupFile(Self.file)
        app.appeared()
        #expect(!app.isAddingAccount)
        #expect(app.setup.setupFileToOpen != nil)

        // The restore closed with no account: the first-run screen opens as usual.
        app.setup.setupFileToOpen = nil
        app.setup.setupFileClosed()
        #expect(app.isAddingAccount)
    }

    @Test func aFileWaitingForASheetHoldsTheFirstRunScreenBackToo() throws {
        let app = try Self.app()
        app.isShowingHelp = true
        app.setup.openSetupFile(Self.file)
        app.appeared()
        #expect(!app.isAddingAccount)
        app.isShowingHelp = false
        app.openPending()
        #expect(app.setup.setupFileToOpen != nil)
    }

    @Test func aFileOpenedWhileBringingWaitsForTheBringToClose() throws {
        let app = try Self.app()
        app.setup.isBringingSetup = true
        app.setup.openSetupFile(Self.file)
        #expect(app.setup.setupFileToOpen == nil)
        app.setup.isBringingSetup = false
        app.openPending()
        #expect(app.setup.setupFileToOpen != nil)
    }

    @Test func aFileOpenedWhileTheFirstRunRestoresWaitsForIt() throws {
        let app = try Self.app()
        app.isAddingAccount = true
        app.setup.firstRunHeld = true
        app.setup.openSetupFile(Self.file)
        #expect(app.isAddingAccount, "the first run stays while its restore runs or reports")
        #expect(app.setup.setupFileToOpen == nil)

        // Left without an account (Done after nothing came, or Back): the first run closes for the file.
        app.setup.firstRunHeld = false
        #expect(!app.isAddingAccount)
        app.openPending()
        #expect(app.setup.setupFileToOpen != nil)
    }

    /// A folder standing in for Documents/Inbox, with a setup file iOS handed over in it.
    static func inbox(with name: String, of fake: FakeSetup = FakeSetup()) throws -> (inbox: URL, file: URL) {
        let made = try SetupModelTests.file(fake)
        let inbox = made.deletingLastPathComponent()
        let file = inbox.appendingPathComponent(name)
        try FileManager.default.moveItem(at: made, to: file)
        return (inbox, file)
    }

    @Test func aFileOpenedAtColdLaunchSurvivesLaunchCleanupAndRestores() async throws {
        let fake = FakeSetup()
        let (inbox, file) = try Self.inbox(with: "opened.outwright-setup", of: fake)
        defer { try? FileManager.default.removeItem(at: inbox) }
        // Launch cleanup runs before iOS hands the URL to the app.
        LaunchCleanup.removeEntries(of: [SetupModel.temporaryFolder], before: Date())
        let app = try Self.app()
        app.setup.openSetupFile(file)
        app.appeared()
        #expect(FileManager.default.fileExists(atPath: file.path))

        let model = try await SetupModelTests.model(fake)
        await model.open(try #require(app.setup.setupFileToOpen).url)
        await model.enter(SetupModelTests.typed)
        await model.restore()
        #expect(model.state == .report(SetupReport(added: FakeSetup.twoAccounts)))
    }

    @Test func staleHandedOverFilesAreSweptWhenARestoreCloses() async throws {
        let (inbox, waiting) = try Self.inbox(with: "waiting.outwright-setup")
        defer { try? FileManager.default.removeItem(at: inbox) }
        let stale = inbox.appendingPathComponent("stale.outwright-setup")
        let other = inbox.appendingPathComponent("other.pdf")
        try Data([1]).write(to: stale)
        try Data([2]).write(to: other)
        let app = try Self.app()
        app.isShowingHelp = true
        app.setup.openSetupFile(waiting)

        app.setup.setupFileClosed(inbox: inbox)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: waiting.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func goingToTheBackgroundSweepsAllButTheFileShowing() async throws {
        let (inbox, showing) = try Self.inbox(with: "showing.outwright-setup")
        defer { try? FileManager.default.removeItem(at: inbox) }
        let stale = inbox.appendingPathComponent("stale.outwright-setup")
        try Data([1]).write(to: stale)
        let app = try Self.app()
        app.setup.openSetupFile(showing)
        #expect(app.setup.setupFileToOpen != nil)

        app.setup.sweepSetupFiles(inbox: inbox)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: showing.path))
    }
}
