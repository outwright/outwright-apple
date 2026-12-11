// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightMacShell
@testable import OutwrightUI

/// An engine host that hands out nothing: the app's model is never started in these tests.
struct IdleEngineHost: EngineHosting {
    func connection() throws(EngineHostFailure) -> any EngineConnection { throw EngineHostFailure(reason: "none") }
    func suspend(grace: Duration) async throws(EngineHostFailure) {}
    func resume() async throws(EngineHostFailure) {}
}

extension AppModel {
    /// The Mac's model on a scripted engine that has not started.
    @MainActor static func mac() -> AppModel {
        let app = AppModel(client: AppModel.engineClient(ScriptedEngine()), host: IdleEngineHost())
        app.capabilities = .mac
        return app
    }
}

/// An editor holding unsaved work whose save waits until the test lets it finish.
@MainActor
final class HeldEditor: UnsavedWork {
    var hasChanges = true
    private var waiting: CheckedContinuation<Bool, Never>?
    private(set) var asked = false

    func saveForQuit() async -> Bool {
        asked = true
        return await withCheckedContinuation { waiting = $0 }
    }

    func finishSave(_ saved: Bool) {
        waiting?.resume(returning: saved)
        waiting = nil
    }
}

/// The system as Quit sees it, recording what Quit did.
@MainActor
final class QuitSystem {
    var sheetOpen = false
    var choice = UnsavedChoice.discard
    private(set) var asked = 0
    private(set) var terminated = 0
    /// What the app's delegate answered when the terminate came, as AppKit asks it.
    private(set) var terminateAnswers: [Bool] = []
    private(set) var answers: [(event: Int, quits: Bool)] = []
    /// Whether the windows are on screen, and the order Quit hid, showed and terminated in.
    private(set) var windowsShown = true
    private(set) var steps: [String] = []
    /// Whether the Q of ⌘Q is still held down.
    var quitKeyDown = false
    weak var quit: MacQuit?

    var system: MacQuit.System {
        MacQuit.System(
            terminate: { [self] in
                terminated += 1
                steps.append("terminate")
                if let quit { terminateAnswers.append(quit.shouldTerminate()) }
            },
            sheetOpen: { [self] in sheetOpen },
            askAboutUnsavedWork: { [self] in
                asked += 1
                return choice
            },
            answer: { [self] event, quits in answers.append((event, quits)) },
            hideWindows: { [self] in
                windowsShown = false
                steps.append("hide")
            },
            showWindows: { [self] in
                windowsShown = true
                steps.append("show")
            },
            quitKeyDown: { [self] in quitKeyDown })
    }

    /// Waits for Quit to have decided `count` times.
    func decided(_ count: Int = 1, fileID: String = #fileID, line: Int = #line) async throws {
        try await waitUntil("Quit to decide", fileID: fileID, line: line) { terminated + answers.count >= count }
    }
}

@MainActor @Suite struct MacQuitTests {
    private let keyWaits = 20
    private let keyPause = Duration.milliseconds(7)
    private let draftPatience = Duration.seconds(30)

    /// Quit with its pauses and patience slept on `sleeps` when given (the test ends each), else
    /// on the system's clock where they never decide the outcome.
    func quitter(
        _ system: QuitSystem, model: AppModel? = .mac(), patience: Duration = .seconds(5),
        draftPatience: Duration? = nil, sleeps: ManualSleeps? = nil
    ) -> MacQuit {
        let draftPatience = draftPatience ?? self.draftPatience
        let quit = if let sleeps {
            MacQuit(
                system: system.system, patience: patience, draftPatience: draftPatience, sheetWaits: 4,
                sheetPause: .milliseconds(5), keyWaits: keyWaits, keyPause: keyPause, sleep: sleeps.sleep)
        } else {
            MacQuit(
                system: system.system, patience: patience, draftPatience: draftPatience, sheetWaits: 4,
                sheetPause: .milliseconds(5), keyWaits: keyWaits, keyPause: keyPause)
        }
        quit.model = model
        system.quit = quit
        return quit
    }

    @Test func withoutAModelQuitTerminatesAtOnce() {
        let system = QuitSystem()
        let quit = quitter(system, model: nil)
        quit.quit(event: 7)
        #expect(system.terminated == 1)
        #expect(system.answers.map(\.event) == [7])
        #expect(system.answers.map(\.quits) == [true])
        #expect(quit.shouldTerminate())
    }

    @Test func quitCommitsThenTerminatesAndTheSystemsAskIsLetThrough() async throws {
        let system = QuitSystem()
        let app = AppModel.mac()
        app.isShowingSettings = true
        let quit = quitter(system, model: app)
        quit.quit(event: 1)
        // The sheets close before anything else.
        #expect(!app.isShowingSettings)
        try await system.decided(2)
        #expect(system.terminated == 1)
        #expect(system.terminateAnswers == [true])
        #expect(system.answers.map(\.quits) == [true])
        #expect(system.asked == 0)
    }

    /// Quit shows at once: the windows go off screen as it starts, the app staying the active one so a
    /// second ⌘Q is still Outwright's, and it terminates after.
    @Test func theWindowsGoAtOnceAndTheAppTerminatesAfter() async throws {
        let system = QuitSystem()
        let quit = quitter(system)
        quit.quit()
        #expect(!system.windowsShown)
        try await system.decided()
        // (A terminate that returns was refused, and the windows come back; here the fake returns.)
        #expect(Array(system.steps.prefix(2)) == ["hide", "terminate"])
    }

    /// A ⌘Q still held down is waited out before the app goes, so its repeats never reach the app that
    /// comes in front; one held too long is waited for only so long.
    @Test func aHeldQuitKeyIsWaitedOut() async throws {
        let sleeps = ManualSleeps()
        defer { sleeps.cancelAll() }
        let system = QuitSystem()
        system.quitKeyDown = true
        let quit = quitter(system, sleeps: sleeps)
        quit.quit()
        try await waitUntil("the key waited out") { sleeps.count(keyPause) == 1 }
        #expect(system.terminated == 0)
        system.quitKeyDown = false
        sleeps.end(keyPause)
        try await system.decided()
        #expect(system.terminated == 1)
        // A key held for good is waited for so many pauses, then the app goes.
        let held = QuitSystem()
        held.quitKeyDown = true
        let stuck = quitter(held, sleeps: sleeps)
        stuck.quit()
        for pause in 0..<keyWaits {
            try await waitUntil("pause \(pause) of the key") { sleeps.count(keyPause) == 1 }
            #expect(held.terminated == 0)
            sleeps.end(keyPause)
        }
        try await held.decided()
        #expect(held.terminated == 1)
    }

    @Test func aTerminateThatReturnsWasRefusedAndTheNextAskQuitsAgain() async throws {
        let system = QuitSystem()
        let quit = quitter(system)
        quit.quit()
        try await system.decided()
        #expect(system.terminated == 1)
        // The system refused: the next ask is not let through, and starts Quit over.
        #expect(!quit.shouldTerminate())
        try await system.decided(2)
        #expect(system.terminated == 2)
    }

    @Test func aSheetThatStaysOpenKeepsTheAppAndCancelsTheEvent() async throws {
        let system = QuitSystem()
        system.sheetOpen = true
        let app = AppModel.mac()
        let quit = quitter(system, model: app)
        quit.quit(event: 3)
        try await system.decided()
        #expect(system.terminated == 0)
        #expect(system.answers.map(\.event) == [3])
        #expect(system.answers.map(\.quits) == [false])
        // The Quit was abandoned: the app is not quitting any more, and its windows are back.
        #expect(!app.usage.view.quitting)
        #expect(system.windowsShown)
        #expect(!quit.shouldTerminate())
    }

    @Test func cancelOverUnsavedWorkKeepsTheApp() async throws {
        let system = QuitSystem()
        system.choice = .cancel
        let app = AppModel.mac()
        let editor = HeldEditor()
        app.editorOpened(editor)
        let quit = quitter(system, model: app)
        quit.quit(event: 4)
        try await system.decided()
        #expect(system.asked == 1)
        #expect(system.terminated == 0)
        #expect(system.answers.map(\.quits) == [false])
        #expect(!editor.asked)
        // Cancelled before anything closed: the windows never went.
        #expect(system.steps.isEmpty)
    }

    @Test func dontSaveQuitsWithoutSaving() async throws {
        let system = QuitSystem()
        system.choice = .discard
        let app = AppModel.mac()
        let editor = HeldEditor()
        app.editorOpened(editor)
        quitter(system, model: app).quit()
        try await system.decided()
        #expect(system.terminated == 1)
        #expect(!editor.asked)
    }

    @Test func aQuitEventWhileTheOwnerDecidesIsAnsweredWithThatDecision() async throws {
        let system = QuitSystem()
        system.choice = .save
        let app = AppModel.mac()
        let editor = HeldEditor()
        app.editorOpened(editor)
        let quit = quitter(system, model: app)
        quit.quit(event: 1)
        try await waitUntil("the editor saving") { editor.asked }
        // A log out while the save runs: not asked again, and answered with the first.
        quit.quit(event: 2)
        #expect(system.asked == 1)
        editor.finishSave(true)
        try await system.decided(3)
        #expect(system.answers.map(\.event) == [1, 2])
        #expect(system.answers.map(\.quits) == [true, true])
        #expect(system.terminated == 1)
    }

    @Test func aFailedSaveKeepsTheApp() async throws {
        let system = QuitSystem()
        system.choice = .save
        let app = AppModel.mac()
        let editor = HeldEditor()
        app.editorOpened(editor)
        let quit = quitter(system, model: app)
        quit.quit(event: 1)
        try await waitUntil("the editor saving") { editor.asked }
        editor.finishSave(false)
        try await system.decided()
        #expect(system.terminated == 0)
        #expect(system.answers.map(\.quits) == [false])
    }

    @Test func aCommitThatTakesTooLongIsWaitedForOnlySoLong() async throws {
        let sleeps = ManualSleeps()
        defer { sleeps.cancelAll() }
        let system = QuitSystem()
        let app = AppModel.mac()
        let held = TestGate()
        defer { held.open() }
        app.keepUntilQuit(Task { await held.wait() })
        let patience = Duration.milliseconds(50)
        let quit = quitter(system, model: app, patience: patience, sleeps: sleeps)
        quit.quit(event: 1)
        try await waitUntil("the patience running") { sleeps.count(patience) == 1 }
        sleeps.end(patience)
        try await system.decided(2)
        #expect(system.terminated == 1)
        #expect(system.answers.map(\.quits) == [true])
        // The commit that ends later answers nothing again.
        held.open()
        try await waitUntil("the commit ended") { !quit.isCommitting }
        #expect(system.terminated == 1)
        #expect(system.answers.count == 1)
    }

    /// The Mac's model with a message open in compose, on an engine whose keeping of it fails or
    /// works; a test holds the keep (`hold("mail.write")`) to have it take as long as it says.
    func writing(fails: Bool) async throws -> (AppModel, ComposeModel, ScriptedEngine) {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "mail.compose":
                return [ScriptedEngine.result(.object(["account": .string("a1"), "text": .string("\n\n")]))]
            case "mail.write":
                if fails { return [ScriptedEngine.error("server_failed")] }
                return [ScriptedEngine.result(.object(["draft": .string("m901"), "sent": .bool(false)]))]
            default:
                return [ScriptedEngine.result(.object([:]))]
            }
        }
        let client = AppModel.engineClient(engine)
        _ = try await client.start()
        let compose = try #require(
            await ComposeModel.start(
                request: ComposeRequest(kind: .new), client: client,
                accounts: [ComposeAccount(id: "a1", name: "Anna", email: "anna@example.org")]))
        compose.subject = "Half written"
        let app = AppModel.mac()
        app.composeOpened(compose)
        return (app, compose, engine)
    }

    @Test func aDraftThatCannotBeKeptStopsTheQuitAndSaysSo() async throws {
        let system = QuitSystem()
        let (app, compose, _) = try await writing(fails: true)
        let quit = quitter(system, model: app)
        quit.quit(event: 1)
        try await system.decided()
        #expect(system.terminated == 0)
        #expect(system.answers.map(\.quits) == [false])
        #expect(system.windowsShown)
        #expect(compose.keepFailure != nil)
    }

    @Test func aDraftSlowToKeepIsWaitedForPastThePatience() async throws {
        let sleeps = ManualSleeps()
        defer { sleeps.cancelAll() }
        let system = QuitSystem()
        let (app, compose, engine) = try await writing(fails: false)
        engine.hold("mail.write")
        defer { engine.release("mail.write") }
        let patience = Duration.milliseconds(20)
        let quit = quitter(system, model: app, patience: patience, sleeps: sleeps)
        quit.quit(event: 1)
        try await engine.whenHeld("mail.write")
        try await waitUntil("the patience running") { sleeps.count(patience) == 1 }
        sleeps.end(patience)
        // Past the patience Quit waits on for the draft, for the draft's patience.
        try await waitUntil("the draft waited for") { sleeps.count(draftPatience - patience) == 1 }
        #expect(system.terminated == 0, "not cut off while the draft is being kept")
        #expect(system.answers.isEmpty)
        engine.release("mail.write")
        try await system.decided(2)
        #expect(system.terminated == 1)
        #expect(system.answers.map(\.quits) == [true])
        #expect(compose.draftID == "m901")
    }

    /// A Quit refused over a draft that could not be kept (a daemon gone can never keep it), its
    /// failure shown: the next Quit quits.
    @Test func aSecondQuitAfterADraftCouldNotBeKeptQuits() async throws {
        let system = QuitSystem()
        let (app, compose, _) = try await writing(fails: true)
        let quit = quitter(system, model: app)
        quit.quit(event: 1)
        try await system.decided()
        #expect(system.terminated == 0)
        #expect(compose.keepFailure != nil)
        quit.quit(event: 2)
        try await system.decided(3)
        #expect(system.answers.map(\.quits) == [false, true])
        #expect(system.terminated == 1)
    }

    /// A draft whose keep goes on past the draft's patience (the engine at work on it, but slow)
    /// stops the Quit, the message still shown being kept; the next Quit quits.
    @Test func aDraftKeptTooLongStopsTheQuitAndASecondQuitQuits() async throws {
        let sleeps = ManualSleeps()
        defer { sleeps.cancelAll() }
        let system = QuitSystem()
        let (app, compose, engine) = try await writing(fails: false)
        engine.hold("mail.write", times: 2)
        defer { engine.release("mail.write") }
        let patience = Duration.milliseconds(20)
        let draftPatience = Duration.milliseconds(100)
        let quit = quitter(system, model: app, patience: patience, draftPatience: draftPatience, sleeps: sleeps)
        quit.quit(event: 1)
        try await engine.whenHeld("mail.write")
        try await waitUntil("the patience running") { sleeps.count(patience) == 1 }
        sleeps.end(patience)
        try await waitUntil("the draft waited for") { sleeps.count(draftPatience - patience) == 1 }
        sleeps.end(draftPatience - patience)
        try await system.decided()
        #expect(system.terminated == 0)
        #expect(system.answers.map(\.quits) == [false])
        #expect(system.windowsShown)
        #expect(compose.isKeepingForQuit, "the message shows it is still being kept")
        quit.quit(event: 2)
        // The draft still not kept, this Quit goes on once its patience is up.
        try await waitUntil("the second patience running") { sleeps.count(patience) == 1 }
        sleeps.end(patience)
        try await system.decided(3)
        #expect(system.answers.map(\.quits) == [false, true])
        #expect(system.terminated == 1)
    }

    /// A Quit that went on over a draft not kept, and ended (the system kept the app), leaves the
    /// next Quit waiting for its draft again.
    @Test func aQuitOverADraftNotKeptIsForgottenOnceItEnded() async throws {
        let system = QuitSystem()
        let (app, compose, _) = try await writing(fails: true)
        let quit = quitter(system, model: app)
        quit.quit(event: 1)
        try await system.decided()
        #expect(compose.keepFailure != nil)
        quit.quit(event: 2)
        try await system.decided(3)
        #expect(system.answers.map(\.quits) == [false, true])
        quit.quit(event: 3)
        try await system.decided(4)
        #expect(system.answers.map(\.quits) == [false, true, false], "the draft not kept stops the Quit again")
    }

    /// A keep that went past the draft's patience but then worked leaves the next Quit waiting for
    /// its draft as ever, never quitting at once.
    @Test func aSlowKeepThatWorkedLeavesTheNextQuitWaiting() async throws {
        let sleeps = ManualSleeps()
        defer { sleeps.cancelAll() }
        let system = QuitSystem()
        let (app, compose, engine) = try await writing(fails: false)
        engine.hold("mail.write")
        defer { engine.release("mail.write") }
        let patience = Duration.milliseconds(20)
        let draftPatience = Duration.milliseconds(50)
        let quit = quitter(system, model: app, patience: patience, draftPatience: draftPatience, sleeps: sleeps)
        quit.quit(event: 1)
        try await engine.whenHeld("mail.write")
        try await waitUntil("the patience running") { sleeps.count(patience) == 1 }
        sleeps.end(patience)
        try await waitUntil("the draft waited for") { sleeps.count(draftPatience - patience) == 1 }
        sleeps.end(draftPatience - patience)
        try await system.decided()
        #expect(system.answers.map(\.quits) == [false])
        // The keep works after all, and its Quit's commit ends.
        engine.release("mail.write")
        try await waitUntil("the draft kept") { compose.draftID != nil && !quit.isCommitting }
        #expect(compose.draftID == "m901")
        #expect(!compose.isKeepingForQuit)
        quit.quit(event: 2)
        try await system.decided(3)
        #expect(system.answers.map(\.quits) == [false, true])
        #expect(!system.steps.contains("hide"), "the next Quit waited for the draft, its windows on screen")
    }

    /// The uninstaller's Quit, after the daemon stopped: the app quits whatever is open, asking nothing.
    @Test func quitWhateverIsOpenQuitsOverADraftAndUnsavedWork() async throws {
        let system = QuitSystem()
        system.choice = .save
        let (app, compose, _) = try await writing(fails: true)
        let editor = HeldEditor()
        app.editorOpened(editor)
        let quit = quitter(system, model: app)
        quit.quit(event: 1, whateverIsOpen: true)
        try await system.decided(2)
        #expect(system.asked == 0)
        #expect(system.answers.map(\.quits) == [true])
        #expect(system.terminated == 1)
        #expect(!compose.isFinished, "the draft is left as it was")
        editor.finishSave(false)
    }

    /// While a draft is being kept the windows stay on screen; the app goes once it is kept.
    @Test func theWindowsStayWhileADraftIsKept() async throws {
        let sleeps = ManualSleeps()
        defer { sleeps.cancelAll() }
        let system = QuitSystem()
        let (app, compose, engine) = try await writing(fails: false)
        engine.hold("mail.write")
        defer { engine.release("mail.write") }
        let quit = quitter(system, model: app, sleeps: sleeps)
        quit.quit(event: 1)
        try await engine.whenHeld("mail.write")
        #expect(system.windowsShown)
        engine.release("mail.write")
        try await system.decided(2)
        #expect(system.terminated == 1)
        #expect(compose.draftID == "m901")
    }
}
