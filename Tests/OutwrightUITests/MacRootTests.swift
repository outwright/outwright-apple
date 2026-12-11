// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// An engine with one account; every other command answers an empty result.
private func daemon() -> ScriptedEngine {
    ScriptedEngine { request, _ in
        switch request.command {
        case "accounts.list":
            let account = JSONValue.object([
                "id": .string("6f1c2e4a-8b3d-4c5e-9f20-1a2b3c4d5e6f"), "name": .string("Work"),
                "address": .string("work@example.org"), "provider": .string("standard"),
                "sync": .object(["state": .string("synced"), "pending": .number(0)])
            ])
            return [ScriptedEngine.result(.object(["accounts": .array([account])]))]
        case "sync.refresh": return [ScriptedEngine.result(.object(["accounts": .array([])]))]
        default: return [ScriptedEngine.result(.object([:]))]
        }
    }
}

/// The Mac's model as its app makes it: the daemon's client, named as the Mac, on the Mac's capabilities.
@MainActor
private func macApp(_ engine: ScriptedEngine, host: FakeEngineHost = FakeEngineHost()) -> AppModel {
    let app = AppModel(client: AppModel.engineClient(engine, name: "outwright-mac"), host: host)
    app.capabilities = .mac
    return app
}

@MainActor @Suite struct MacRootTests {
    @Test func quittingCommitsAPendingMove() async throws {
        var account = ""
        var id = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            id = await mail.add(account)
        }
        world.app.capabilities = .mac
        world.app.pendingMail.stage([.archive([id])], hiding: [id], text: "Archived")
        await world.app.prepareToQuit()
        #expect(world.app.pendingMail.current == nil)
        #expect(await world.mail.message(id)?.folder == world.mail.folder(account, .archive))
    }

    @Test func quittingWithNothingPendingAsksTheEngineNothing() async throws {
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            await mail.add(account)
        }
        world.app.capabilities = .mac
        let asked = await world.engine.commands.count
        await world.app.prepareToQuit()
        #expect(await world.engine.commands.count == asked)
        #expect(world.app.engineStatus == .ready)
    }

    @Test func aMacReachingItsDaemonAgainStillSaysItIsTheMac() async {
        let first = daemon()
        let second = daemon()
        let app = macApp(first, host: FakeEngineHost(connections: [second]))
        await app.startEngine()
        // The daemon goes (it was stopped, or restarted): the next return to the front reaches it again.
        await first.close()
        await app.refresh()
        #expect(app.engineStatus == .gone)
        await app.sceneChanged(toActive: true).value
        #expect(app.engineStatus == .ready)
        #expect(await first.clientNames == ["outwright-mac"])
        #expect(await second.clientNames == ["outwright-mac"])
    }

    /// A daemon that goes while the app stays in front is reached again on its own, without waiting
    /// for the app to come back to the front.
    @Test func aDaemonLostWhileInFrontIsReachedAgain() async throws {
        let first = daemon()
        let host = FakeEngineHost(connections: [daemon()])
        let app = macApp(first, host: host)
        app.reconnectDelays = [.milliseconds(1)]
        await app.startEngine()
        await first.close()
        await app.refresh()
        try await waitUntil { app.engineStatus == .ready }
        #expect(app.engineStatus == .ready)
        #expect(await host.connectionsGiven == 1)
    }

    /// The attempts are bounded: a daemon that cannot be reached leaves the app gone, trying no more.
    @Test func reachingTheDaemonAgainGivesUpAfterItsAttempts() async throws {
        let first = daemon()
        let host = FakeEngineHost()
        let app = macApp(first, host: host)
        app.reconnectDelays = [.milliseconds(1), .milliseconds(1), .milliseconds(1)]
        await app.startEngine()
        await first.close()
        await app.refresh()
        try await waitUntil { app.engineReconnects == 3 }
        // The attempts ended: none follows the third.
        await app.engineReconnect?.value
        #expect(app.engineReconnects == 3)
        #expect(app.engineStatus == .gone)
    }

    /// Quit stops the attempts.
    @Test func quittingStopsReachingTheDaemon() async throws {
        let first = daemon()
        let host = FakeEngineHost(connections: [daemon()])
        let app = macApp(first, host: host)
        // The attempt waits until the quit has come: only a quit that does not stop it lets it run.
        app.reconnectDelays = [waitLimit]
        await app.startEngine()
        await first.close()
        await app.refresh()
        try await waitUntil("the attempts begun") { app.engineReconnect != nil }
        let attempts = app.engineReconnect
        app.closeSheetsForQuit()
        await attempts?.value
        #expect(app.engineReconnects == 0)
        #expect(await host.connectionsGiven == 0)
    }

    /// The phone reaches its engine again only on its return to the front, as before.
    @Test func thePhoneDoesNotReachItsEngineAgainOnItsOwn() async throws {
        let first = daemon()
        let host = FakeEngineHost(connections: [daemon()])
        let app = AppModel(client: AppModel.engineClient(first), host: host)
        app.reconnectDelays = [.milliseconds(1)]
        await app.startEngine()
        await first.close()
        await app.refresh()
        // The loss taken: attempts would have begun with it, and are awaited if they did.
        try await waitUntil("the engine gone") { app.engineStatus == .gone }
        await app.engineReconnect?.value
        #expect(app.engineStatus == .gone)
        #expect(await host.connectionsGiven == 0)
    }
}

@Suite struct QuitRequestsTests {
    @Test func aRequestIsAnsweredOnce() {
        var requests = QuitRequests()
        let request = requests.begin()
        let first = requests.answer(request)
        let again = requests.answer(request)
        #expect(first?.quits == true)
        #expect(again == nil)
    }

    @Test func aStaleAnswerNeverAnswersALaterRequest() {
        var requests = QuitRequests()
        let first = requests.begin()
        let firstAnswered = requests.answer(first)
        let second = requests.begin()
        // The first request's timer fires late: the second waits for its own commit or timer.
        let stale = requests.answer(first)
        let own = requests.answer(second)
        let again = requests.answer(second)
        #expect(firstAnswered != nil)
        #expect(stale == nil)
        #expect(own != nil)
        #expect(again == nil)
    }

    @Test func anAnsweredRequestMakesTheAppReadyToTerminate() {
        var requests = QuitRequests()
        #expect(!requests.isReady)
        let request = requests.begin()
        #expect(!requests.isReady)
        let answered = requests.answer(request)
        #expect(answered?.quits == true)
        #expect(requests.isReady)
    }

    @Test func aRefusedTerminateMakesTheNextQuitCommitAgain() {
        var requests = QuitRequests()
        let first = requests.begin()
        let answered = requests.answer(first)
        #expect(answered != nil)
        // AppKit refused (a sheet was still on a window): the app is still running.
        requests.terminateRefused()
        #expect(!requests.isReady)
        // The next Quit is a request of its own, answered by its own commit, not straight away.
        let second = requests.begin()
        #expect(!requests.isReady)
        let own = requests.answer(second)
        #expect(own != nil)
        #expect(requests.isReady)
    }

    @Test func anUnansweredRequestIsOvertakenByTheNext() {
        var requests = QuitRequests()
        let first = requests.begin()
        let second = requests.begin()
        let stale = requests.answer(first)
        let own = requests.answer(second)
        #expect(stale == nil)
        #expect(own != nil)
    }

    /// The quit event (a log out, a restart, the Dock) is answered only with the decision, once the
    /// commit is done: not when it arrives.
    @Test func aQuitEventIsAnsweredOnlyWithItsDecision() {
        var requests = QuitRequests()
        let request = requests.begin(event: 7)
        // Nothing answers the event while the commit runs.
        #expect(requests.unansweredEvents == [7])
        let answer = requests.answer(request)
        #expect(answer == QuitAnswer(quits: true, events: [7]))
        #expect(requests.unansweredEvents.isEmpty)
        #expect(requests.answer(request) == nil)
    }

    /// A quit the app gives up (a sheet stayed, Cancel on unsaved work) tells the event it does not
    /// quit, and the app is not ready to terminate.
    @Test func anAbandonedQuitTellsItsEventItStays() {
        var requests = QuitRequests()
        let request = requests.begin(event: 7)
        #expect(requests.answer(request, staying: true) == QuitAnswer(quits: false, events: [7]))
        #expect(!requests.isReady)
    }

    /// A quit event that comes while the owner is asked about unsaved work is answered with what
    /// they decide, by the one request.
    @Test func anEventJoiningAnOpenRequestIsAnsweredWithIt() {
        var requests = QuitRequests()
        let request = requests.begin(event: 1)
        requests.join(event: 2)
        #expect(requests.answer(request, staying: true) == QuitAnswer(quits: false, events: [1, 2]))
        // With no request open, a joining event waits for the next.
        requests.join(event: 3)
        let next = requests.begin()
        #expect(requests.answer(next) == QuitAnswer(quits: true, events: [3]))
    }

    /// An event whose request was overtaken is answered with the later one, never left hanging and
    /// never answered twice.
    @Test func anOvertakenEventIsAnsweredWithTheLaterRequest() {
        var requests = QuitRequests()
        let first = requests.begin(event: 1)
        let second = requests.begin(event: 2)
        #expect(requests.answer(first) == nil)
        #expect(requests.answer(second) == QuitAnswer(quits: true, events: [1, 2]))
        #expect(requests.answer(second) == nil)
    }
}

@MainActor @Suite struct MacWindowsTests {
    @Test func aMacOpensEveryComposeInAWindowOfItsOwn() {
        let app = AppModel()
        app.capabilities = .mac
        app.compose(.new)
        app.compose(.reply("m4"))
        // Neither waits for the other, and nothing is presented as a sheet.
        #expect(app.composeWindows.map(\.kind) == [.new, .reply("m4")])
        #expect(app.composeRequest == nil)
        #expect(app.pendingCompose == nil)
        let second = app.composeWindows[1]
        #expect(app.composeWindow(second.id) == second)
    }

    @Test func aClosedWindowsRequestIsGone() {
        let app = AppModel()
        app.capabilities = .mac
        app.compose(.new)
        app.openMessageWindow("m7")
        let compose = app.composeWindows[0].id
        let message = app.messageWindows[0].id
        #expect(app.messageWindow(message)?.message == "m7")
        app.windowClosed(compose)
        app.windowClosed(message)
        #expect(app.composeWindow(compose) == nil)
        #expect(app.messageWindow(message) == nil)
    }

    @Test func eachWindowIsHandedOutToOpenOnce() {
        let app = AppModel()
        app.capabilities = .mac
        app.compose(.new)
        app.openMessageWindow("m7")
        let compose = app.composeWindows[0].id
        let message = app.messageWindows[0].id
        // Whichever window asks first opens them; the others are given nothing.
        #expect(app.windowsToOpen() == [.compose(compose), .message(message)])
        #expect(app.windowsToOpen().isEmpty)
        app.compose(.reply("m4"))
        let reply = app.composeWindows[1].id
        #expect(app.windowsToOpen() == [.compose(reply)])
    }

    @Test func aRequestClosedBeforeItOpenedIsNotOpened() {
        let app = AppModel()
        app.capabilities = .mac
        app.compose(.new)
        app.windowClosed(app.composeWindows[0].id)
        #expect(app.windowsToOpen().isEmpty)
    }

    @Test func thePhoneKeepsComposeOnItsSheet() {
        let app = AppModel()
        app.compose(.new)
        app.compose(.reply("m4"))
        #expect(app.composeWindows.isEmpty)
        #expect(app.composeRequest?.kind == .new)
        #expect(app.pendingCompose?.kind == .reply("m4"))
    }

    /// A clicked new-mail notification on the Mac opens its message in a window of its own, as a
    /// double-click does; the summary of many opens its account's Inbox in the main window.
    @Test func aClickedNoticeOpensItsMessageInAWindowOnTheMac() {
        let app = AppModel()
        app.capabilities = .mac
        app.showMessage(MessageRequest(message: "m9", account: "a1"))
        #expect(app.messageWindows.map(\.message) == ["m9"])
        #expect(app.messageToOpen == nil)
        app.showMessage(MessageRequest(message: nil, account: "a1"))
        #expect(app.messageWindows.count == 1)
        #expect(app.selectedTab == .mail)
    }

    @Test func aMessageOpensInAWindowOnlyWhereThereAreWindows() {
        let phone = AppModel()
        phone.openMessageWindow("m7")
        #expect(phone.messageWindows.isEmpty)
    }
}

@MainActor @Suite struct QuitClosesSheetsTests {
    @Test func quittingClosesEverySheetTheModelPresents() {
        let app = AppModel()
        app.capabilities = .mac
        app.isAddingAccount = true
        app.isShowingSettings = true
        app.isShowingHelp = true
        app.personToShow = PersonRequest(address: MailAddress(email: "bo@example.org"))
        app.eventToShow = EventRequest(event: "e1", occurrence: nil)
        app.showNewContact()
        app.showNewEvent()
        app.setup.isBringingSetup = true
        app.signInFailure = "Not signed in"
        app.localSheet(UUID(), isOpen: true)
        let closes = app.localSheetCloses
        // Something waits for a sheet to close: it must not open as the sheets close.
        app.pendingPerson = PersonRequest(address: MailAddress(email: "cy@example.org"))
        app.pendingEvent = EventRequest(event: "e2", occurrence: nil)

        app.closeSheetsForQuit()

        #expect(!app.isPresenting)
        #expect(app.eventToShow == nil)
        #expect(app.signInFailure == nil)
        // The screens' own sheets are told to close.
        #expect(app.localSheetCloses != closes)
        app.openPending()
        #expect(app.personToShow == nil && app.eventToShow == nil)
    }
}

@Suite struct MessageLeadingTests {
    @Test func aMessageBesideTheListWidensAndOnePushedOverItGoesBack() {
        #expect(MessageLeading.of(inPane: false) == .back)
        #expect(MessageLeading.of(inPane: true) == .widen)
    }
}

@MainActor @Suite struct ClosesForQuitTests {
    @Test func aPresentationClosesWhenTheAppQuits() {
        let app = AppModel()
        app.capabilities = .mac
        // A screen's own presentation, as `closesForQuit` holds it: an alert, a dialog, a sheet.
        var shown: String? = "Allow mail.example.org?"
        let watching = QuitSheets.closing.sink { _ in shown = nil }
        app.closeSheetsForQuit()
        #expect(shown == nil)
        watching.cancel()
    }

    @Test func nothingClosesBeforeQuit() {
        var shown = true
        let watching = QuitSheets.closing.sink { _ in shown = false }
        let app = AppModel()
        app.compose(.new)
        app.openPending()
        #expect(shown)
        watching.cancel()
    }
}
