// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// Compose while the engine is slow to answer or fails: the sheet shows at once and can always be
/// left, and what fails is said where the owner is.
@MainActor @Suite struct ComposeWaitsTests {
    private let bo = MailAddress(email: "bo@example.org")

    /// Send handed to an engine that does not answer: the sheet can be left, and a send that then
    /// fails keeps the message in Drafts and says so where the owner went.
    @Test func aSheetLeftWhileItsSendWaitsSaysTheMessageWasNotSent() async throws {
        let app = AppModel()
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.to = [bo]
        model.subject = "Skickas"
        await rig.writing.hold("mail.write")
        await rig.writing.failWrites(["server_failed"])
        let sending = Task { try? await model.send() }
        try await rig.writing.whenHeld("mail.write")
        #expect(model.leavesAtOnce, "✕ leaves the sheet while the send waits")
        let gone = app.composeGone(model)
        await rig.writing.release("mail.write")
        await sending.value
        await gone.value
        #expect(app.messageNotSent)
        #expect(app.draftNotKept == nil)
        let writes = await rig.writes()
        #expect(writes.map { $0["send"] } == ["yes", "no"], "the message is kept as a draft after the failed send")
    }

    /// A new message's keep the engine did not answer may have made a draft: the next keep makes no
    /// second one, and says it was not confirmed.
    @Test func aNewMessageKeepNotAnsweredIsNotKeptAsASecondDraft() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.subject = "Utkast"
        await rig.writing.failWrites(["not_answered"])
        await #expect(throws: ComposeError.notConfirmed) { try await model.keep() }
        model.subject = "Utkast 2"
        await #expect(throws: ComposeError.notConfirmed) { try await model.keep() }
        #expect(await rig.writes().count == 1)
    }

    /// A sheet left while its send waits, and the engine does not answer the send: it may have gone,
    /// so it is neither called not sent nor written again as a draft.
    @Test func aSheetLeftWhileItsSendIsNotAnsweredNeitherSaysNotSentNorKeepsItAgain() async throws {
        let app = AppModel()
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.to = [bo]
        model.subject = "Skickas"
        await rig.writing.hold("mail.write")
        await rig.writing.failWrites(["not_answered"])
        let sending = Task { try? await model.send() }
        try await rig.writing.whenHeld("mail.write")
        let gone = app.composeGone(model)
        await rig.writing.release("mail.write")
        await sending.value
        await gone.value
        #expect(!app.messageNotSent)
        #expect(app.draftNotKept == .notConfirmed)
        #expect(await rig.writes().map { $0["send"] } == ["yes"])
    }

    /// A new message's keep whose connection closed after it was asked of the engine may have made a
    /// draft, as one not answered may: it says not confirmed, and the next keep makes no second one.
    @Test func aNewMessageKeepCutOffAfterItWentIsNotConfirmed() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.subject = "Utkast"
        await rig.writing.hold("mail.write")
        let keeping = Task { () -> ComposeError? in
            do throws(ComposeError) {
                try await model.keep()
                return nil
            } catch {
                return error
            }
        }
        try await rig.writing.whenHeld("mail.write")
        await rig.engine.close()
        #expect(await keeping.value == .notConfirmed)
        await rig.writing.release("mail.write")
        model.subject = "Utkast 2"
        await #expect(throws: ComposeError.notConfirmed) { try await model.keep() }
        #expect(await rig.writes().count == 1)
    }

    /// A keep whose connection closed before it was asked of the engine did nothing: a plain failure.
    @Test func aKeepCutOffBeforeItWentIsAPlainFailure() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.subject = "Utkast"
        await rig.engine.close()
        await #expect(throws: ComposeError.store) { try await model.keep() }
        #expect(await rig.writes().isEmpty)
    }

    /// The same for a message already kept as a draft: its send not answered is not kept again.
    @Test func aKeptMessageWhoseSendIsNotAnsweredIsNotKeptAgain() async throws {
        let app = AppModel()
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.to = [bo]
        model.subject = "Skickas"
        try await model.keep()
        model.subject = "Skickas nu"
        await rig.writing.failWrites(["not_answered"])
        await #expect(throws: ComposeError.notConfirmed) { try await model.send() }
        await app.composeGone(model).value
        #expect(!app.messageNotSent)
        #expect(app.draftNotKept == .notConfirmed)
        #expect(await rig.writes().map { $0["send"] } == ["no", "yes"])
    }

    /// A sheet left while its send waits and then goes says nothing more.
    @Test func aSheetLeftWhileItsSendWaitsSaysNothingWhenItIsSent() async throws {
        let app = AppModel()
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.to = [bo]
        await rig.writing.hold("mail.write")
        let sending = Task { try? await model.send() }
        try await rig.writing.whenHeld("mail.write")
        let gone = app.composeGone(model)
        await rig.writing.release("mail.write")
        await sending.value
        await gone.value
        #expect(!app.messageNotSent)
        #expect(app.draftNotKept == nil)
        #expect(await rig.writes().count == 1)
    }

    /// The sheet shows once the engine has started the message: the people for the suggestions come
    /// after, and are suggested once they are there.
    @Test func theSheetDoesNotWaitForThePeople() async throws {
        let rig = try await ComposeRig.make { await $0.setPeople([MailAddress(name: "Bo", email: "bo@example.org")]) }
        await rig.writing.hold("mail.people")
        let came = Came()
        let started = Task {
            let model = await rig.start()
            came.yes = true
            return model
        }
        try await rig.writing.whenHeld("mail.people")
        try await waitUntil { came.yes }
        let cameWhileHeld = came.yes
        await rig.writing.release("mail.people")
        let shown = try #require(await started.value)
        #expect(cameWhileHeld, "the model came while the people were held")
        try await waitUntil { !shown.suggestions(for: "bo").isEmpty }
        #expect(shown.suggestions(for: "bo").map(\.email) == ["bo@example.org"])
    }

    /// Another sender chosen whose signature the engine can't give: the old one stays, and the sheet
    /// says so; choosing it again tries again.
    @Test func aSignatureThatCannotBeHadIsSaid() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("new", ["account": .string("a1"), "text": .string("\n\nAnna A\n"), "signature": .string("Anna A")])
            await writing.setSignature("Bo B", for: "a2")
        }
        let model = try await rig.model(.new, accounts: [ComposeRig.anna, ComposeRig.bo], accountInView: "a1")
        let editor = FakeComposeEditor()
        model.editor = editor
        await rig.writing.setStartFailure("server_failed")
        model.choose(ComposeSender(account: "a2"))
        await model.signatureSwap?.value
        #expect(model.signatureNotChanged)
        #expect(editor.signatures.isEmpty)
        await rig.writing.setStartFailure(nil)
        model.choose(ComposeSender(account: "a2"))
        await model.signatureSwap?.value
        #expect(!model.signatureNotChanged)
        #expect(editor.signatures == ["Bo B"])
    }

    /// Save draft from ✕ while the engine is slow: the sheet shows it is being kept and can be left,
    /// and leaving it keeps the draft once, not twice.
    @Test func aDraftBeingKeptShowsItAndIsKeptOnce() async throws {
        let app = AppModel()
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.subject = "Utkast"
        await rig.writing.hold("mail.write")
        let closing = Task { await model.closeAsked() }
        try await rig.writing.whenHeld("mail.write")
        #expect(model.isClosing)
        #expect(model.leavesAtOnce)
        let gone = app.composeGone(model)
        await rig.writing.release("mail.write")
        #expect(await closing.value)
        await gone.value
        #expect(!model.isClosing)
        #expect(app.draftNotKept == nil)
        #expect(await rig.writes().count == 1)
    }

    /// A draft that can't be kept after the sheet was left says so in the list.
    @Test func aDraftLeftWhileBeingKeptThatFailsIsSaid() async throws {
        let app = AppModel()
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.subject = "Utkast"
        await rig.writing.hold("mail.write")
        await rig.writing.failWrites(["no_folder"])
        let closing = Task { await model.closeAsked() }
        try await rig.writing.whenHeld("mail.write")
        let gone = app.composeGone(model)
        await rig.writing.release("mail.write")
        #expect(await closing.value == false)
        await gone.value
        #expect(app.draftNotKept == .noDraftsFolder)
    }
}

/// Whether something came.
@MainActor
private final class Came {
    var yes = false
}
