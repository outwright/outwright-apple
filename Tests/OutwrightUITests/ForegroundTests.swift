// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The app's trips to the front and the background, and accounts arriving, on the engine. Watching
/// the Inboxes, syncing the calendars and contacts of a new account, prefetching bodies and taking
/// a new password are the engine's (Go: TestNetworkChangedWatchesAgainOnNewConnections,
/// TestAReplacedSyncersInboxIsWatched, TestTheInboxsNewInvitationsGetTheirBodyAndOtherMailDoesNot,
/// TestASuspendedEngineHoldsNoFile, TestACommandDuringSuspendWaitsForResume,
/// TestAPasswordIsCheckedBeforeItIsKept).
@MainActor @Suite struct ForegroundTests {
    /// An added account shows at once with its folders, and everything is brought in step.
    @Test func anAddedAccountShowsWithItsFoldersAndIsBroughtInStep() async throws {
        let world = try await MailWorld.make()
        let added = await world.mail.addAccount("anna@example.org")
        let account = try #require(await world.app.client.accounts().first)
        await world.app.setup.accountAdded(account)
        #expect(world.app.engineAccounts.map(\.id) == [added])
        #expect(world.app.engineFolders.contains { $0.account == added && $0.kind == .inbox })
        #expect(await world.commands("sync.refresh").last?.params == ["area": "all"])
    }

    /// The Mac's Sync button asks the engine to bring everything in step and doesn't wait for it
    /// (`wait` no): the work shows as it goes, and the lists follow their broadcasts. A pull waits.
    @Test func testSyncButtonDoesNotWait() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        await world.app.syncNow()
        #expect(await world.commands("sync.refresh").map(\.params) == [["area": "all", "wait": "no"]])
        await world.app.pullRefresh()
        #expect(await world.commands("sync.refresh").dropFirst().first?.params["wait"] == nil)
    }

    /// A Sync or a pull the engine fails is told over the list, and goes once one works.
    @Test func aFailedSyncOrPullIsTold() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        await world.mail.fail("sync.refresh")
        await world.app.pullRefresh()
        #expect(world.app.refreshFailed)
        await world.mail.succeed("sync.refresh")
        await world.app.syncNow()
        #expect(!world.app.refreshFailed)
        await world.mail.fail("sync.refresh")
        await world.app.syncNow()
        #expect(world.app.refreshFailed)
    }

    /// A pull brings in step what the list shows, and nothing else: the other folders, contacts and
    /// calendars come with the engine's own syncs (its start and resume, and every 15 minutes).
    @Test func aPullSyncsOnlyWhatTheListShows() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        await world.app.pullRefresh()
        // A barrier: a later command started on the main actor after the pull, through the same
        // path to the engine (the client's call). Each step of that path takes its work in order,
        // so a refresh of anything else the pull started reaches the engine before it.
        let barrier = Task { @MainActor in
            await world.app.onEngineResult { client throws(ClientError) in try await client.networkChanged() }
        }
        _ = await barrier.value
        #expect(await world.commands("sync.network_changed").count == 1)
        #expect(await world.commands("sync.refresh").map { $0.params["area"] } == ["shown"])
    }

    /// Restored accounts show the same way.
    @Test func restoredAccountsShowAtOnce() async throws {
        let world = try await MailWorld.make()
        await world.mail.addAccount("anna@example.org")
        await world.mail.addAccount("bo@example.org")
        await world.app.setup.restoredFromSetup()
        #expect(world.app.engineAccounts.map(\.address) == ["anna@example.org", "bo@example.org"])
        #expect(Set(world.app.engineFolders.map(\.account)).count == 2)
    }

    /// A network change in the front reaches the engine; one that comes right after a trip to the
    /// background waits for it and asks nothing of the suspended engine.
    @Test func aNetworkChangeReachesTheEngineOnlyInTheFront() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        await world.app.networkChanged().value
        #expect(await world.commands("sync.network_changed").count == 1)
        world.app.sceneChanged(toActive: false, grace: .milliseconds(10))
        await world.app.networkChanged().value
        #expect(await world.commands("sync.network_changed").count == 1)
        await world.app.sceneChanged(toActive: true).value
        await world.app.networkChanged().value
        #expect(await world.commands("sync.network_changed").count == 2)
    }

    /// A metered connection the system tells of while the engine is suspended reaches it on the
    /// return to the front.
    @Test func aMeteredConnectionWhileSuspendedIsToldOnTheReturn() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        await world.app.networkPath(expensive: false, constrained: false).value
        #expect(await world.commands("sync.metered").map(\.params) == [["metered": "no"]])
        world.app.sceneChanged(toActive: false, grace: .milliseconds(10))
        await world.app.networkPath(expensive: true, constrained: false).value
        #expect(await world.commands("sync.metered").count == 1)
        await world.app.sceneChanged(toActive: true).value
        #expect(await world.commands("sync.metered").map(\.params) == [["metered": "no"], ["metered": "yes"]])
    }

    /// Mail the engine tells of while the app goes to the background (its broadcasts during the
    /// suspension's grace) is no failure of the list: the list says nothing went wrong, and shows
    /// the mail on the return to the front.
    @Test func mailToldWhileSuspendedShowsOnTheReturnAndIsNoFailure() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            await mail.add(anna, subject: "One")
        }
        let defaults = try #require(UserDefaults(suiteName: "front-\(UUID().uuidString)"))
        let model = InboxModel(app: world.app, scope: .allAccounts, defaults: defaults)
        await model.settled()
        await world.app.sceneChanged(toActive: false, grace: .milliseconds(10)).value
        let added = await world.mail.add(anna, subject: "Two", thread: "t-two")
        let inbox = await world.mail.folder(anna, .inbox)
        // Its unread count marks when the app has taken the broadcast and handed it to the list.
        await world.broadcast(MailBroadcast(account: anna, folder: inbox, added: [added], threads: ["t-two"], unread: 917))
        try await waitUntil("the broadcast taken") { world.app.engineFolders.first { $0.id == inbox }?.unread == 917 }
        await model.settled()
        #expect(!model.failed)
        await world.app.sceneChanged(toActive: true).value
        try await waitUntil { model.sections.flatMap(\.rows).contains { $0.id == added } }
        await model.settled()
        #expect(model.sections.flatMap(\.rows).contains { $0.id == added })
        #expect(!model.failed)
    }

    /// What the Calendar tab and an event's details read on moves when the engine first answers, on
    /// every return to the front, when the accounts change and with each calendar broadcast: a tab
    /// made at launch, before the engine answered, is never left empty.
    @Test func theCalendarsReadMovesWheneverTheEngineAnswersAgain() async throws {
        var before: CalendarReads?
        let world = try await MailWorld.make(prepare: { app in before = app.calendarReads }) { mail in
            await mail.addAccount("anna@example.org")
        }
        var seen = [try #require(before)]
        #expect(!seen[0].ready)
        func moved() -> Bool {
            let now = world.app.calendarReads
            defer { seen.append(now) }
            return !seen.contains(now)
        }
        #expect(moved() && world.app.calendarReads.ready)
        await world.app.sceneChanged(toActive: false, grace: .milliseconds(10)).value
        await world.app.sceneChanged(toActive: true).value
        #expect(moved() && world.app.calendarReads.ready)
        await world.engine.broadcast("calendar", .object(["account": .string(world.app.engineAccounts[0].id)]))
        try await waitUntil { !seen.contains(world.app.calendarReads) }
        #expect(moved())
        await world.mail.addAccount("bo@example.org")
        await world.app.reloadEngineAccounts()
        #expect(moved())
    }

    /// The grace runs from the trip to the background, as iOS's background task does: what waited
    /// before the suspension (here the return to the front before it) is not given again, or the
    /// suspension outlasts the task and iOS kills the app holding the store (#247).
    @Test func theGraceCountsFromTheTripToTheBackground() async throws {
        let mail = FakeMailEngine()
        await mail.addAccount("anna@example.org")
        let engine = ScriptedEngine(mail.script)
        // The resume takes 300 ms of the clock the grace is counted in, which only the test moves.
        let clock = HandClock()
        let host = FakeEngineHost(engine: engine, resuming: { await clock.advance(by: .milliseconds(300)) })
        let app = AppModel(client: AppModel.engineClient(engine), host: host)
        app.graceClock = { clock.now }
        await app.startEngine()
        await app.sceneChanged(toActive: false, grace: .milliseconds(10)).value
        app.sceneChanged(toActive: true)
        await app.sceneChanged(toActive: false, grace: .milliseconds(500)).value
        let given = await host.suspends
        #expect(given.count == 2)
        #expect(given.last == .milliseconds(200), "given \(given)")
    }

    /// A suspension the engine says still holds a file is told, so the background task is kept for
    /// it; the next one that lets everything go is told too.
    @Test func aSuspensionStillHoldingAFileIsTold() async throws {
        let held = AppModel(client: AppModel.engineClient(ScriptedEngine()), host: FakeEngineHost(suspendFails: true))
        await held.sceneChanged(toActive: false, grace: .milliseconds(10)).value
        #expect(held.engineHeldFiles)
        let clean = AppModel(client: AppModel.engineClient(ScriptedEngine()), host: FakeEngineHost())
        await clean.sceneChanged(toActive: false, grace: .milliseconds(10)).value
        #expect(!clean.engineHeldFiles)
    }

    /// A quick trip to the background suspends the engine and resumes it, in that order.
    @Test func aQuickTripToTheBackgroundResumesTheEngine() async throws {
        let mail = FakeMailEngine()
        await mail.addAccount("anna@example.org")
        let engine = ScriptedEngine(mail.script)
        let host = FakeEngineHost(engine: engine)
        let app = AppModel(client: AppModel.engineClient(engine), host: host)
        await app.startEngine()
        app.sceneChanged(toActive: false, grace: .milliseconds(10))
        await app.sceneChanged(toActive: true).value
        let given = await host.suspends
        #expect(given.count == 1 && given.allSatisfy { $0 <= .milliseconds(10) })
        #expect(await host.calls == ["suspend", "resume"])
        #expect(await !engine.suspended)
        #expect(app.engineStatus == .ready)
        await app.networkChanged().value
        #expect(app.engineStatus == .ready)
    }
}
