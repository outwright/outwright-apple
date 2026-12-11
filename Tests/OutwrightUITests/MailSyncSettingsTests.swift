// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The sync settings as Settings shows and changes them (L142): how far back mail is kept, and
/// what is downloaded ahead, the engine's own settings for every account.
@MainActor @Suite struct MailSyncSettingsTests {
    private typealias Key = MailSyncSettings.Key

    private func loaded() async throws -> (MailWorld, MailSyncSettings) {
        let world = try await MailWorld.make { mail in _ = await mail.addAccount("anna@example.org") }
        let settings = MailSyncSettings(app: world.app)
        await settings.load()
        return (world, settings)
    }

    @Test func theEnginesValuesAreShown() async throws {
        let (_, settings) = try await loaded()
        #expect(settings.select(.window)?.value == "90")
        #expect(settings.select(.window)?.choices.count == 10)
        #expect(settings.toggle(.fetchAhead) == true)
        #expect(settings.toggle(.onMobileData) == true)
        #expect(settings.select(.largestMessage)?.value == "10")
        #expect(settings.select(.space)?.value == "2048")
        #expect(Key.allCases.allSatisfy { !settings.notSaved($0) })
    }

    @Test func nothingIsShownBeforeTheEngineAnswers() {
        let settings = MailSyncSettings(app: AppModel())
        #expect(settings.select(.window) == nil)
        #expect(settings.toggle(.fetchAhead) == nil)
    }

    @Test func theChoicesReadInWholeUnits() async throws {
        let (_, settings) = try await loaded()
        let window = try #require(settings.select(.window)).choices
        #expect(window.first { $0.value == "90" }?.amount == .days(90))
        #expect(window.first { $0.value == "365" }?.amount == .years(1))
        #expect(window.first { $0.value == "3650" }?.amount == .years(10))
        let space = try #require(settings.select(.space)).choices
        #expect(space.first { $0.value == "512" }?.amount == .megabytes(512))
        #expect(space.first { $0.value == "2048" }?.amount == .gigabytes(2))
        let largest = try #require(settings.select(.largestMessage)).choices
        #expect(largest.first { $0.value == "64" }?.amount == .megabytes(64))
    }

    @Test func aChosenWindowIsWrittenThroughTheClient() async throws {
        let (world, settings) = try await loaded()
        await settings.set(.window, to: "365")
        #expect(await world.mail.accountsFake.settings["sync_window_days"]?.string == "365")
        #expect(settings.select(.window)?.value == "365")
        #expect(!settings.notSaved(.window))
    }

    @Test func aSwitchIsWrittenThroughTheClient() async throws {
        let (world, settings) = try await loaded()
        await settings.set(.onMobileData, to: false)
        #expect(await world.mail.accountsFake.settings["fetch_ahead_metered"]?.bool == false)
        #expect(settings.toggle(.onMobileData) == false)
    }

    @Test func aValueOutsideTheChoicesTheEngineRejectsIsNotKept() async throws {
        let (world, settings) = try await loaded()
        await settings.set(.space, to: "3000")
        // It reached the engine, which answered that the value is not among its choices.
        let asked = await world.engine.settingsRequests.last
        #expect(asked?["key"]?.string == "fetch_ahead_total_mb" && asked?["value"]?.string == "3000")
        #expect(await world.mail.accountsFake.log.last == "set fetch_ahead_total_mb")
        #expect(settings.notSaved(.space))
        #expect(settings.select(.space)?.value == "2048")
        #expect(await world.mail.accountsFake.settings["fetch_ahead_total_mb"] == nil)
    }

    @Test func aChangeTheEngineDeclinesIsNotKept() async throws {
        let (world, settings) = try await loaded()
        await world.mail.changeAccounts { $0.refusedSettings["fetch_ahead"] = "declined" }
        await settings.set(.fetchAhead, to: false)
        #expect(settings.notSaved(.fetchAhead))
        #expect(settings.toggle(.fetchAhead) == true)
    }

    @Test func aChangeWhileTheEngineCannotBeAskedShowsTheValueItHolds() async throws {
        let (world, settings) = try await loaded()
        world.app.engineSuspended = true
        await settings.set(.window, to: "365")
        await settings.set(.onMobileData, to: false)
        #expect(settings.select(.window)?.value == "90")
        #expect(settings.toggle(.onMobileData) == true)
        #expect(settings.notSaved(.window) && settings.notSaved(.onMobileData))
    }

    @Test func aRefusalIsShownForTheSettingItWasFor() async throws {
        let (_, settings) = try await loaded()
        await settings.set(.window, to: "45")
        #expect(settings.notSaved(.window))
        #expect(!settings.notSaved(.space) && !settings.notSaved(.fetchAhead))
    }

    @Test func aSavedChangeClearsAnEarlierRefusal() async throws {
        let (_, settings) = try await loaded()
        await settings.set(.window, to: "45")
        #expect(settings.notSaved(.window))
        await settings.set(.window, to: "30")
        #expect(!settings.notSaved(.window))
        #expect(settings.select(.window)?.value == "30")
    }

    @Test func anEarlierAnswerLandingLateLeavesTheLaterChoice() async throws {
        let (world, settings) = try await loaded()
        let held = AnswerHold()
        let mail = world.mail
        await world.engine.setSettingsScript { request in
            if request["value"]?.string == "365" { await held.wait() }
            return await mail.settingsAnswer(request)
        }
        let first = Task { await settings.set(.window, to: "365") }
        try await world.until { await world.engine.settingsRequests.contains { $0["value"]?.string == "365" } }
        await settings.set(.window, to: "30")
        await held.open()
        await first.value
        #expect(settings.select(.window)?.value == "30")
    }

    @Test func aFailureLeavesAnotherSettingsChangeInFlight() async throws {
        let (world, settings) = try await loaded()
        let held = AnswerHold()
        let mail = world.mail
        await world.engine.setSettingsScript { request in
            if request["value"]?.string == "5120" { await held.wait() }
            return await mail.settingsAnswer(request)
        }
        let space = Task { await settings.set(.space, to: "5120") }
        try await world.until { await world.engine.settingsRequests.contains { $0["value"]?.string == "5120" } }
        await settings.set(.window, to: "45")
        #expect(settings.select(.space)?.value == "5120")
        await held.open()
        await space.value
        #expect(settings.select(.space)?.value == "5120")
    }

    @Test func aValueOutsideTheChoicesIsShownAmongThem() async throws {
        let (world, settings) = try await loaded()
        await world.mail.changeAccounts { $0.settings["sync_window_days"] = .string("45") }
        await settings.load()
        let window = try #require(settings.select(.window))
        #expect(window.value == "45")
        #expect(window.choices.map(\.value) == ["7", "14", "30", "45", "60", "90", "180", "365", "730", "1825", "3650"])
    }

    @Test func aChoiceIsAWholeNumberAboveNothing() {
        #expect(MailSyncSettings.choice("0", of: .window) == nil)
        #expect(MailSyncSettings.choice("abc", of: .space) == nil)
        #expect(MailSyncSettings.choice("-5", of: .largestMessage) == nil)
        #expect(MailSyncSettings.choice("99999999999999999999", of: .window) == nil)
    }

    @Test func theSettingsLoadOnceTheEngineAnswers() async throws {
        let world = try await MailWorld.make(starts: false, prepare: { _ in })
        let settings = MailSyncSettings(app: world.app)
        await settings.load()
        #expect(settings.select(.window) == nil)
        await world.app.startEngine()
        await settings.load()
        #expect(settings.select(.window)?.value == "90")
    }

    @Test func aValueChangedElsewhereIsShownWhenReadAgain() async throws {
        let (world, settings) = try await loaded()
        await world.mail.changeAccounts { $0.settings["fetch_ahead_total_mb"] = .string("5120") }
        await settings.load()
        #expect(settings.select(.space)?.value == "5120")
    }
}

/// Holds whoever waits until it is opened.
private actor AnswerHold {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}
