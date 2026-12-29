// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightMacShell
@testable import OutwrightUI

/// How the Mac app quits: the commit of what is open, the owner's choice over unsaved work, a
/// held ⌘Q, a draft kept first, and the system's own asks.
@MainActor
@Suite struct MacQuitScenarioTests {
    private let keyWaits = 20
    private let keyPause = Duration.milliseconds(7)
    private let sheetPause = Duration.milliseconds(5)
    private let draftPatience = Duration.seconds(30)
    private let patience = Duration.seconds(5)

    /// Quit with its pauses and patience slept on `sleeps`, which the test ends.
    func quitter(
        _ system: QuitSystem, model: AppModel? = .mac(), patience: Duration? = nil, draftPatience: Duration? = nil,
        sleeps: ManualSleeps
    ) -> MacQuit {
        let quit = MacQuit(
            system: system.system, patience: patience ?? self.patience, draftPatience: draftPatience ?? self.draftPatience,
            sheetWaits: 4, sheetPause: sheetPause, keyWaits: keyWaits, keyPause: keyPause, sleep: sleeps.sleep)
        quit.model = model
        system.quit = quit
        return quit
    }

    /// The Mac's model with a message open in compose, on an engine whose keeping of it fails or
    /// works; a step holds the keep (`hold("mail.write")`) to have it take as long as it says.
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

    @Test(.scenario) func quittingWithWhatIsOpen() async throws {
        try await step("without a model quit terminates at once") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let system = QuitSystem()
            let quit = quitter(system, model: nil, sleeps: sleeps)
            quit.quit(event: 7)
            #expect(system.terminated == 1)
            #expect(system.answers.map(\.event) == [7])
            #expect(system.answers.map(\.quits) == [true])
            #expect(quit.shouldTerminate())
        }

        try await step("quit closes the sheets, hides the windows at once, terminates and lets the system's ask through") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let system = QuitSystem()
            let app = AppModel.mac()
            app.isShowingSettings = true
            let quit = quitter(system, model: app, sleeps: sleeps)
            quit.quit(event: 1)
            #expect(!app.isShowingSettings)
            #expect(!system.windowsShown)
            try await system.decided(2)
            #expect(system.terminated == 1)
            #expect(system.terminateAnswers == [true])
            #expect(system.answers.map(\.quits) == [true])
            #expect(system.asked == 0)
            #expect(Array(system.steps.prefix(2)) == ["hide", "terminate"])
            // A terminate that returned was refused: the next ask is not let through and quits again.
            #expect(!quit.shouldTerminate())
            try await system.decided(3)
            #expect(system.terminated == 2)
        }

        try await step("a held ⌘Q is waited out by its pauses, one held for good goes after the pause count") {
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

            let held = QuitSystem()
            held.quitKeyDown = true
            quitter(held, sleeps: sleeps).quit()
            for pause in 0..<keyWaits {
                try await waitUntil("pause \(pause) of the key") { sleeps.count(keyPause) == 1 }
                #expect(held.terminated == 0)
                sleeps.end(keyPause)
            }
            try await held.decided()
            #expect(held.terminated == 1)
        }

        try await step("a sheet that stays open keeps the app and cancels the event") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let system = QuitSystem()
            system.sheetOpen = true
            let app = AppModel.mac()
            let quit = quitter(system, model: app, sleeps: sleeps)
            quit.quit(event: 3)
            for pause in 0..<4 {
                try await waitUntil("pause \(pause) of the sheet") { sleeps.count(sheetPause) == 1 }
                sleeps.end(sheetPause)
            }
            try await system.decided()
            #expect(system.terminated == 0)
            #expect(system.answers.map(\.event) == [3])
            #expect(system.answers.map(\.quits) == [false])
            #expect(!app.usage.view.quitting)
            #expect(system.windowsShown)
            #expect(!quit.shouldTerminate())
        }

        try await step("cancel over unsaved work keeps the app, don't save quits without saving") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let system = QuitSystem()
            system.choice = .cancel
            let app = AppModel.mac()
            let editor = HeldEditor()
            app.editorOpened(editor)
            quitter(system, model: app, sleeps: sleeps).quit(event: 4)
            try await system.decided()
            #expect(system.asked == 1)
            #expect(system.terminated == 0)
            #expect(system.answers.map(\.quits) == [false])
            #expect(!editor.asked)
            // Cancelled before anything closed: the windows never went.
            #expect(system.steps.isEmpty)

            let discarding = QuitSystem()
            discarding.choice = .discard
            let other = AppModel.mac()
            let unsaved = HeldEditor()
            other.editorOpened(unsaved)
            quitter(discarding, model: other, sleeps: sleeps).quit()
            try await discarding.decided()
            #expect(discarding.terminated == 1)
            #expect(!unsaved.asked)
        }

        try await step("a quit event while the owner decides is answered with that decision, a failed save keeps the app") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let system = QuitSystem()
            system.choice = .save
            let app = AppModel.mac()
            let editor = HeldEditor()
            app.editorOpened(editor)
            let quit = quitter(system, model: app, sleeps: sleeps)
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

            let failing = QuitSystem()
            failing.choice = .save
            let other = AppModel.mac()
            let unsaved = HeldEditor()
            other.editorOpened(unsaved)
            quitter(failing, model: other, sleeps: sleeps).quit(event: 1)
            try await waitUntil("the editor saving") { unsaved.asked }
            unsaved.finishSave(false)
            try await failing.decided()
            #expect(failing.terminated == 0)
            #expect(failing.answers.map(\.quits) == [false])
        }

        try await step("a commit that takes too long is waited for only so long, and answers nothing again later") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let system = QuitSystem()
            let app = AppModel.mac()
            let held = TestGate()
            defer { held.open() }
            app.keepUntilQuit(Task { await held.wait() })
            let wait = Duration.milliseconds(50)
            let quit = quitter(system, model: app, patience: wait, sleeps: sleeps)
            quit.quit(event: 1)
            try await waitUntil("the patience running") { sleeps.count(wait) == 1 }
            sleeps.end(wait)
            try await system.decided(2)
            #expect(system.terminated == 1)
            #expect(system.answers.map(\.quits) == [true])
            held.open()
            try await waitUntil("the commit ended") { !quit.isCommitting }
            #expect(system.terminated == 1)
            #expect(system.answers.count == 1)
        }

        try await step("a draft that cannot be kept stops the quit and says so, a second quit quits, a third stops again") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let system = QuitSystem()
            let (app, compose, _) = try await writing(fails: true)
            let quit = quitter(system, model: app, sleeps: sleeps)
            quit.quit(event: 1)
            try await system.decided()
            #expect(system.terminated == 0)
            #expect(system.answers.map(\.quits) == [false])
            #expect(system.windowsShown)
            #expect(compose.keepFailure != nil)
            quit.quit(event: 2)
            try await system.decided(3)
            #expect(system.answers.map(\.quits) == [false, true])
            #expect(system.terminated == 1)
            // The Quit that went on ended (the system kept the app): the next waits for its draft again.
            quit.quit(event: 3)
            try await system.decided(4)
            #expect(system.answers.map(\.quits) == [false, true, false])
        }

        try await step("a draft slow to keep keeps the windows on screen and is waited for past the patience") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let system = QuitSystem()
            let (app, compose, engine) = try await writing(fails: false)
            engine.hold("mail.write")
            defer { engine.release("mail.write") }
            let wait = Duration.milliseconds(20)
            let quit = quitter(system, model: app, patience: wait, sleeps: sleeps)
            quit.quit(event: 1)
            try await engine.whenHeld("mail.write")
            #expect(system.windowsShown)
            try await waitUntil("the patience running") { sleeps.count(wait) == 1 }
            sleeps.end(wait)
            // Past the patience Quit waits on for the draft, for the draft's patience.
            try await waitUntil("the draft waited for") { sleeps.count(draftPatience - wait) == 1 }
            #expect(system.terminated == 0, "not cut off while the draft is being kept")
            #expect(system.answers.isEmpty)
            engine.release("mail.write")
            try await system.decided(2)
            #expect(system.terminated == 1)
            #expect(system.answers.map(\.quits) == [true])
            #expect(compose.draftID == "m901")
        }

        try await step("a draft kept too long stops the quit and a second quit quits; a keep that worked leaves the next quit waiting") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let system = QuitSystem()
            let (app, compose, engine) = try await writing(fails: false)
            engine.hold("mail.write", times: 2)
            defer { engine.release("mail.write") }
            let wait = Duration.milliseconds(20)
            let draft = Duration.milliseconds(100)
            let quit = quitter(system, model: app, patience: wait, draftPatience: draft, sleeps: sleeps)
            quit.quit(event: 1)
            try await engine.whenHeld("mail.write")
            try await waitUntil("the patience running") { sleeps.count(wait) == 1 }
            sleeps.end(wait)
            try await waitUntil("the draft waited for") { sleeps.count(draft - wait) == 1 }
            sleeps.end(draft - wait)
            try await system.decided()
            #expect(system.terminated == 0)
            #expect(system.answers.map(\.quits) == [false])
            #expect(system.windowsShown)
            #expect(compose.isKeepingForQuit, "the message shows it is still being kept")
            quit.quit(event: 2)
            // The draft still not kept, this Quit goes on once its patience is up.
            try await waitUntil("the second patience running") { sleeps.count(wait) == 1 }
            sleeps.end(wait)
            try await system.decided(3)
            #expect(system.answers.map(\.quits) == [false, true])
            #expect(system.terminated == 1)
        }

        try await step("a keep that went past the draft's patience but worked leaves the next quit waiting for its draft") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let system = QuitSystem()
            let (app, compose, engine) = try await writing(fails: false)
            engine.hold("mail.write")
            defer { engine.release("mail.write") }
            let wait = Duration.milliseconds(20)
            let draft = Duration.milliseconds(50)
            let quit = quitter(system, model: app, patience: wait, draftPatience: draft, sleeps: sleeps)
            quit.quit(event: 1)
            try await engine.whenHeld("mail.write")
            try await waitUntil("the patience running") { sleeps.count(wait) == 1 }
            sleeps.end(wait)
            try await waitUntil("the draft waited for") { sleeps.count(draft - wait) == 1 }
            sleeps.end(draft - wait)
            try await system.decided()
            #expect(system.answers.map(\.quits) == [false])
            engine.release("mail.write")
            try await waitUntil("the draft kept") { compose.draftID != nil && !quit.isCommitting }
            #expect(compose.draftID == "m901")
            #expect(!compose.isKeepingForQuit)
            quit.quit(event: 2)
            try await system.decided(3)
            #expect(system.answers.map(\.quits) == [false, true])
            #expect(!system.steps.contains("hide"), "the next Quit waited for the draft, its windows on screen")
        }

        try await step("quit whatever is open quits over a draft and unsaved work, asking nothing") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let system = QuitSystem()
            system.choice = .save
            let (app, compose, _) = try await writing(fails: true)
            let editor = HeldEditor()
            app.editorOpened(editor)
            let quit = quitter(system, model: app, sleeps: sleeps)
            quit.quit(event: 1, whateverIsOpen: true)
            try await system.decided(2)
            #expect(system.asked == 0)
            #expect(system.answers.map(\.quits) == [true])
            #expect(system.terminated == 1)
            #expect(!compose.isFinished, "the draft is left as it was")
            editor.finishSave(false)
        }
    }
}
