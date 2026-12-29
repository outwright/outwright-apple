// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// Compose on the engine: the engine starts the message and keeps it; the model holds what the
/// owner writes and hands it over whole.
@MainActor @Suite struct ComposeModelTests {
    private let anna = ComposeRig.anna
    private let bo = ComposeRig.bo

    private func address(_ email: String, _ name: String? = nil) -> MailAddress { MailAddress(name: name, email: email) }

    // MARK: - Starting

    /// A reply is what the engine starts: its recipients, prefixed subject, signature and quote; the
    /// quote stays under the editor, out of the owner's text.
    @Test func testReplyQuotesFromEngine() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("reply", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "subject": .string("Sv: Möte"),
                "text": .string("\n\nAnna A\n"), "signature": .string("Anna A"), "reply": .bool(true),
                "quote": .object([
                    "header": .array([.string("Från: Bo <bo@example.org>"), .string("Ämne: Möte")]),
                    "text": .string("Ses i morgon klockan tio.")
                ])
            ])
        }
        let model = try await rig.model(.reply("m1"))
        let asked = try #require(await rig.commands("mail.compose").first)
        #expect(asked.params["kind"] == "reply")
        #expect(asked.params["id"] == "m1")
        #expect(model.subject == "Sv: Möte")
        #expect(model.to.map(\.email) == ["bo@example.org"])
        #expect(model.purpose == .reply)
        #expect(model.quoted?.text == "Ses i morgon klockan tio.")
        #expect(model.quoted?.header.first == "Från: Bo <bo@example.org>")
        #expect(model.bodyHTML.contains("Anna A"))

        model.typed("<div>Gärna.</div><div>Anna A</div>")
        try await model.send()
        let write = try #require(await rig.writes().first)
        #expect(write["kind"] == "reply")
        #expect(write["id"] == "m1")
        #expect(write["whole"] == "yes")
        #expect(write["html"] == "<div>Gärna.</div><div>Anna A</div>")
        #expect(write["html"]?.contains("Ses i morgon") == false, "the engine quotes, not the phone")
    }

    @Test func fromFollowsTheEnginesStart() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("reply", ["account": .string("a2"), "to": addressesJSON("eva@example.org")])
        }
        let reply = try await rig.model(.reply("m1"), accounts: [anna, bo], accountInView: "a1")
        #expect(reply.from == "a2")
        let fresh = try await rig.model(.new, accounts: [anna, bo], accountInView: "a2")
        #expect(fresh.from == "a2")
        #expect(await rig.commands("mail.compose").last?.params["account"] == "a2")
        let inAll = try await rig.model(.new, accounts: [anna, bo])
        #expect(inAll.from == "a1")
    }

    @Test func defaultAccountIsUsedForNewMailInAllAccounts() async throws {
        let rig = try await ComposeRig.make()
        let all = try await rig.model(.new, accounts: [anna, bo], defaultAccount: "a2")
        #expect(all.from == "a2")
        // An account in view wins over the default; one that is gone is not used.
        let inView = try await rig.model(.new, accounts: [anna, bo], accountInView: "a1", defaultAccount: "a2")
        #expect(inView.from == "a1")
        let gone = try await rig.model(.new, accounts: [anna, bo], defaultAccount: "a9")
        #expect(gone.from == "a1")
    }

    @Test func titleSaysWhatIsWritten() async throws {
        let rig = try await ComposeRig.make()
        let kinds: [(ComposeRequest.Kind, ComposeModel.Purpose)] = [
            (.new, .new), (.reply("m1"), .reply), (.replyAll("m1"), .reply), (.forward("m1"), .forward)
        ]
        for (kind, purpose) in kinds {
            #expect(try await rig.model(kind).purpose == purpose)
        }
    }

    /// A message to someone (a person card, an event's people) starts with them, and closing it
    /// unchanged keeps nothing.
    @Test func aMessageToSomeoneStartsWithThem() async throws {
        let rig = try await ComposeRig.make()
        let card = try await rig.model(.to(address("bo@example.org")))
        #expect(card.to.map(\.email) == ["bo@example.org"])
        let people = try await rig.model(.people([address("bo@example.org"), address("eva@example.org")], subject: "Möte"))
        #expect(people.to.count == 2)
        #expect(people.subject == "Möte")
        try await people.close()
        #expect(await rig.writes().isEmpty)
    }

    // MARK: - Keeping

    /// A message closed with changes is kept through the engine, whole as the owner made it; the
    /// next keep writes the same draft again, and a draft opened and closed unchanged writes nothing.
    @Test func testDraftSavesThroughEngine() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "subject": .string("Utkast"),
                "text": .string("Hej Bo")
            ])
        }
        let untouched = try await rig.model()
        try await untouched.close()
        #expect(await rig.writes().isEmpty)

        let model = try await rig.model()
        model.to = [address("bo@example.org", "Bo")]
        model.subject = "Utkast"
        model.typed("<div>Hej Bo</div>")
        try await model.keep()
        model.subject = "Utkast 2"
        try await model.close()
        let writes = await rig.writes()
        #expect(writes.count == 2)
        let first = try #require(writes.first)
        #expect(first["kind"] == "new")
        #expect(first["id"] == nil)
        #expect(first["account"] == "a1")
        #expect(first["to"] == "\"Bo\" <bo@example.org>")
        #expect(first["subject"] == "Utkast")
        #expect(first["html"] == "<div>Hej Bo</div>")
        #expect(first["send"] == "no")
        #expect(first["whole"] == "yes")
        #expect(writes.last?["kind"] == "draft")
        #expect(writes.last?["id"] == "m901")
        #expect(writes.last?["subject"] == "Utkast 2")
        #expect(model.isFinished)

        let reopened = try await rig.model(.draft("m901"))
        #expect(reopened.subject == "Utkast")
        #expect(reopened.draftID == "m901")
        try await reopened.close()
        #expect(await rig.writes().count == 2)
    }

    /// Keeps that overlap (the background, then ✕) keep one draft: the second waits for the first's
    /// draft and writes it again.
    @Test func overlappingKeepsKeepOneDraft() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.subject = "Först"
        async let background: Void = model.keepInTheBackground()
        model.subject = "Sedan"
        async let closing = model.closeAsked()
        _ = await (background, closing)
        let writes = await rig.writes()
        #expect(writes.map { $0["kind"] } == ["new", "draft"])
        #expect(writes.last?["id"] == "m901")
    }

    /// The app going to the background keeps what is written in an open message, and only then
    /// is the engine suspended (a write to a suspended engine would wait for the return).
    @Test func theTripToTheBackgroundKeepsTheOpenDraftBeforeTheEngineIsSuspended() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.subject = "Halvfärdigt"
        let host = FakeEngineHost(engine: rig.engine)
        let app = AppModel(client: AppModel.engineClient(ScriptedEngine()), host: host)
        await app.startEngine()
        app.composeOpened(model)
        await app.sceneChanged(toActive: false, grace: .milliseconds(10)).value
        #expect(await rig.writes().count == 1)
        #expect(model.draftID == "m901")
        #expect(!model.isFinished)
        #expect(await host.calls == ["suspend"])
        await rig.engine.resume()
    }

    /// Delete draft while a keep is on its way deletes the draft that keep makes.
    @Test func deletingTheDraftWaitsForAKeepUnderWay() async throws {
        let rig = try await ComposeRig.make()
        await rig.writing.hold("mail.write")
        let model = try await rig.model()
        model.subject = "Bort"
        let keeping = Task { await model.keepInTheBackground() }
        try await rig.writing.whenHeld("mail.write")
        // Delete draft is asked while the keep is with the engine.
        let discarding = Task { try await model.discardDraft() }
        try await runLoopTurned()
        await rig.writing.release("mail.write")
        try await discarding.value
        await keeping.value
        #expect(await rig.commands("mail.delete").map { $0.params["ids"] } == ["m901"])
        #expect(model.isFinished)
    }

    @Test func goingToTheBackgroundKeepsTheDraftAndTheComposeStaysOpen() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.subject = "Halvfärdigt"
        try await model.keep()
        #expect(!model.isFinished)
        #expect(model.draftID == "m901")
        try await model.close()
        #expect(await rig.writes().count == 1, "closing unchanged since the keep writes nothing more")
    }

    @Test func closeReportsAFailureAndStaysOpen() async throws {
        let rig = try await ComposeRig.make { await $0.failWrites(["no_folder"]) }
        let model = try await rig.model()
        model.subject = "Kept?"
        await #expect(throws: ComposeError.noDraftsFolder) { try await model.close() }
        #expect(!model.isFinished)
        model.discard()
        #expect(model.isFinished)
    }

    @Test func aDraftNotKeptOnTheWayToTheBackgroundIsSaid() async throws {
        let rig = try await ComposeRig.make { await $0.failWrites(["no_folder"]) }
        let model = try await rig.model()
        await model.keepInTheBackground()
        #expect(model.keepFailure == nil, "nothing written, nothing to keep")
        model.subject = "Kept?"
        await model.keepInTheBackground()
        #expect(model.keepFailure == .noDraftsFolder)
        #expect(!model.isFinished)
    }

    @Test func closingAsksWhenTheDraftCannotBeKept() async throws {
        let rig = try await ComposeRig.make { await $0.failWrites(["server_failed"]) }
        let model = try await rig.model()
        model.subject = "Kept?"
        #expect(!(await model.closeAsked()))
        #expect(model.keepFailure == .store)
        #expect(await model.closeAsked())
        #expect(model.isFinished)
    }

    @Test func xWithChangesAsks() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        #expect(model.closeChoice == .close)
        model.subject = "Halvfärdigt"
        #expect(model.closeChoice == .ask)
    }

    @Test func deleteDraftRemovesTheSavedDraft() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", ["account": .string("a1"), "subject": .string("Utkast")])
        }
        let reopened = try await rig.model(.draft("m7"))
        reopened.typed("<div>Ändrat</div>")
        try await reopened.discardDraft()
        #expect(reopened.isFinished)
        #expect(await rig.commands("mail.delete").map(\.params) == [["ids": "m7"]])
        #expect(await rig.writes().isEmpty)

        // A message never saved just closes: nothing is written or deleted.
        let fresh = try await rig.model()
        fresh.subject = "Aldrig sparat"
        try await fresh.discardDraft()
        #expect(fresh.isFinished)
        #expect(await rig.commands("mail.delete").count == 1)
        #expect(await rig.writes().isEmpty)
    }

    /// A refused delete leaves the message open, its draft kept, and says why.
    @Test func refusedDraftDeleteKeepsTheSheetOpen() async throws {
        let rig = try await ComposeRig.make { await $0.setRefusesDelete(true) }
        let model = try await rig.model()
        model.subject = "Utkast"
        try await model.keep()
        model.subject = "Utkast, ändrat"
        await #expect(throws: ComposeError.store) { try await model.discardDraft() }
        #expect(!model.isFinished)
        #expect(model.closeChoice == .ask)
        #expect(model.draftID == "m901")
    }

    // MARK: - Sending

    /// Send keeps the message and queues it to be sent, in one write; nothing more is written after.
    @Test func testSendQueues() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        await #expect(throws: ComposeError.noRecipients) { try await model.send() }
        #expect(await rig.writes().isEmpty)
        model.to = [address("bo@example.org")]
        model.bcc = [address("hemlig@example.org")]
        model.subject = "Skickas"
        try await model.send()
        let writes = await rig.writes()
        #expect(writes.count == 1)
        #expect(writes.first?["send"] == "yes")
        #expect(writes.first?["to"] == "bo@example.org")
        #expect(writes.first?["bcc"] == "hemlig@example.org")
        #expect(writes.first?["subject"] == "Skickas")
        #expect(model.isFinished)
        try await model.close()
        // Every write the model started has ended: none more came.
        await model.writesDone()
        #expect(await rig.writes().count == 1)
    }

    /// With a hold, Send asks the engine to hold the send and keeps the change it queued, for Undo;
    /// without one, it asks for no hold.
    @Test func testHeldSendCarriesTheHold() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.sendHold = 10
        model.to = [address("bo@example.org")]
        try await model.send()
        #expect(await rig.writes().last?["hold"] == "10")
        #expect(model.held?.pending == "p1")
        #expect(model.held?.draft == model.draftID)
        #expect(model.held?.hold == .seconds(10))
        let plain = try await rig.model()
        plain.to = [address("bo@example.org")]
        try await plain.send()
        #expect(await rig.writes().last?["hold"] == nil)
        #expect(plain.held == nil)
    }

    /// The engine asks the owner's word to send unencrypted: the sheet's choice shows, and the yes
    /// sends again with `chosen`.
    @Test func testUnencryptedChoiceSendsWithChosen() async throws {
        let rig = try await ComposeRig.make { await $0.setAsksUnencrypted(true) }
        let model = try await rig.model()
        model.to = [address("bo@example.org")]
        await #expect(throws: ComposeError.needsProtectionChoice(missing: [address("bo@example.org")])) {
            try await model.send()
        }
        #expect(!model.isFinished)
        try await model.send(choice: .sendPlain)
        let writes = await rig.writing.writes
        #expect(writes.map(\.chosen) == [false, true])
        #expect(writes.last?.params["send"] == "yes")
        #expect(model.isFinished)
    }

    /// An address still typed in a line when the engine asks the owner's word stays a recipient,
    /// so the answer sends to it too (the sheet clears what was typed as it asks).
    @Test func testTypedAddressKeptOnProtectionError() async throws {
        let rig = try await ComposeRig.make { await $0.setAsksUnencrypted(true) }
        let model = try await rig.model()
        model.to = [address("bo@example.org")]
        await #expect(throws: ComposeError.self) {
            try await model.send(typed: [.to: "cy@example.org"])
        }
        #expect(model.to.map(\.email) == ["bo@example.org", "cy@example.org"])
        try await model.send(choice: .sendPlain)
        #expect(await rig.writing.writes.last?.params["to"]?.contains("cy@example.org") == true)
    }

    /// While the message is being sent, ✕ closes nothing and Delete draft deletes nothing: the send
    /// ends first.
    @Test func testCloseDisabledWhileSending() async throws {
        let rig = try await ComposeRig.make()
        await rig.writing.hold("mail.write")
        let model = try await rig.model()
        model.to = [address("bo@example.org")]
        model.subject = "Skickas"
        let sending = Task { try await model.send() }
        try await rig.writing.whenHeld("mail.write")
        #expect(model.isSending)
        #expect(!model.canClose)
        let discarded = try await ended("Delete draft refused") { try await model.discardDraft() }
        #expect(throws: ComposeError.alreadySending) { try discarded.get() }
        #expect(await rig.commands("mail.delete").isEmpty)
        await rig.writing.release("mail.write")
        try await sending.value
        #expect(model.isFinished)
        #expect(model.canClose)
    }

    /// The sheet gone while the message is being sent (a window closed, a swipe): the close waits for
    /// the send, and a send that failed keeps the message as a draft, or says it could not.
    @Test func testCloseDuringAFailedSendKeepsTheDraft() async throws {
        let rig = try await ComposeRig.make()
        await rig.writing.hold("mail.write")
        await rig.writing.failWrites(["internal"])
        let model = try await rig.model()
        model.to = [address("bo@example.org")]
        model.subject = "Skickas"
        let sending = Task { try await model.send() }
        try await rig.writing.whenHeld("mail.write")
        model.subject = "Skickas, ändrat"
        // The sheet goes while the send is with the engine: the close waits for it.
        let closing = Task { try await model.close() }
        try await runLoopTurned()
        await rig.writing.release("mail.write")
        try await closing.value
        await #expect(throws: ComposeError.store) { try await sending.value }
        let writes = await rig.writes()
        #expect(writes.count == 2)
        #expect(writes.last?["send"] != "yes")
        #expect(writes.last?["subject"] == "Skickas, ändrat")
        #expect(model.isFinished)
    }

    /// Cancelling the unencrypted choice keeps the draft as it was kept: the engine did nothing, and
    /// the message stays open as the owner wrote it; closing it then leaves it in Drafts, never sent
    /// unencrypted.
    @Test func testUnencryptedChoiceCancelKeepsDraft() async throws {
        let rig = try await ComposeRig.make { await $0.setAsksUnencrypted(true) }
        let model = try await rig.model()
        model.to = [address("bo@example.org")]
        model.subject = "Hemligt"
        model.typed("<div>Text</div>")
        try await model.keep()
        await #expect(throws: ComposeError.needsProtectionChoice(missing: [address("bo@example.org")])) {
            try await model.send()
        }
        // The owner answers Cancel: no choice is sent; the message stays open as written.
        #expect(!model.isFinished)
        #expect(model.draftID == "m901")
        #expect(model.subject == "Hemligt")
        #expect(model.bodyHTML == "<div>Text</div>")
        // Then ✕: the draft stays as it was kept, and nothing goes out unencrypted.
        #expect(await model.closeAsked())
        #expect(model.isFinished)
        let writes = await rig.writing.writes
        #expect(writes.count == 2)
        #expect(writes.allSatisfy { !$0.chosen })
        #expect(await rig.commands("mail.delete").isEmpty)
    }

    /// A send the engine refuses says why, stays open, and adds the typed recipients only once.
    @Test func testFailedSendShowsReason() async throws {
        let rig = try await ComposeRig.make { await $0.failWrites(["too_large", "resolve_failed", "no_folder", "server_failed"]) }
        let model = try await rig.model()
        model.to = [address("bo@example.org")]
        await #expect(throws: ComposeError.tooLarge) { try await model.send() }
        await #expect(throws: ComposeError.notWritable) { try await model.send() }
        let typed: [RecipientList: String] = [.cc: "carl@example.org"]
        await #expect(throws: ComposeError.noDraftsFolder) { try await model.send(typed: typed) }
        #expect(model.cc.isEmpty)
        await #expect(throws: ComposeError.store) { try await model.send(typed: typed) }
        #expect(model.cc.isEmpty)
        #expect(!model.isFinished)
        try await model.send(typed: typed)
        #expect(model.cc.map(\.email) == ["carl@example.org"])
        #expect(model.isFinished)
    }

    @Test func pastedRecipientsAreAllSent() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        try await model.send(typed: [.to: "a@x.example, b@y.example", .cc: "Cy <c@z.example>;"])
        let write = try #require(await rig.writes().first)
        #expect(write["to"] == "a@x.example, b@y.example")
        #expect(write["cc"] == "\"Cy\" <c@z.example>")
    }

    @Test func typedTextThatIsNoAddressRefusesTheSendAndNamesIt() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.to = [address("bo@example.org")]
        await #expect(throws: ComposeError.notAnAddress("bo at work")) {
            try await model.send(typed: [.to: "a@x.example, bo at work"])
        }
        #expect(!model.isFinished)
        #expect(model.to.map(\.email) == ["bo@example.org"])
        #expect(await rig.writes().isEmpty)
    }

    @Test func duplicateRecipientIsSkipped() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.add([address("bo@example.org")], to: .to)
        model.add([address("BO@example.org"), address("carl@example.org"), address("carl@example.org")], to: .cc)
        #expect(model.to.map(\.email) == ["bo@example.org"])
        #expect(model.cc.map(\.email) == ["carl@example.org"])
        try await model.send(typed: [.bcc: "bo@example.org, dora@example.org"])
        #expect(await rig.writes().first?["bcc"] == "dora@example.org")
    }

    // MARK: - Recipients

    @Test func suggestionsFromThePeopleTheEngineKnows() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.setPeople([
                MailAddress(name: "Carl Svensson", email: "carl@example.org"), MailAddress(email: "dora@example.org")
            ])
        }
        let model = try await rig.model()
        // The people are read once the sheet shows.
        await model.peopleRead?.value
        #expect(model.suggestions(for: "car").map(\.email) == ["carl@example.org"])
        #expect(model.suggestions(for: "Svens").first?.name == "Carl Svensson")
        #expect(model.suggestions(for: "dor").map(\.email) == ["dora@example.org"])
        #expect(model.suggestions(for: "").isEmpty)
        model.to = [address("carl@example.org")]
        #expect(model.suggestions(for: "car").isEmpty, "someone on the message is not suggested again")
    }

    @Test func typedRecipientsAreReadAsAddresses() {
        #expect(RecipientParser.address(from: " bo@example.org, ") == MailAddress(name: nil, email: "bo@example.org"))
        let named: MailAddress? = RecipientParser.address(from: "Bo Ek <bo@example.org>")
        #expect(named?.email == "bo@example.org")
        #expect(named?.name == "Bo Ek")
        #expect(RecipientParser.address(from: "bo") == nil)
        #expect(RecipientParser.address(from: "bo@") == nil)
        #expect(RecipientParser.address(from: "a b@example.org") == nil)
        #expect(RecipientParser.address(from: "bo@example.org\r\nBcc: x@example.org") == nil)
    }

    /// A pasted list, one address a line, is read as that many addresses.
    @Test func addressesOnLinesOfTheirOwnAreSplit() {
        let (found, rest) = RecipientParser.split("a@example.org\nb@example.org\r\nc@example.org\rnot one")
        #expect(found.map(\.email) == ["a@example.org", "b@example.org", "c@example.org"])
        #expect(rest == ["not one"])
    }

    /// An address typed in a recipient line and ended with a comma is one recipient, its address
    /// as typed (a letter outside ASCII before the @ too), nothing left over: the e2e tests wait for
    /// the recipient by that address.
    @Test func anAddressEndedWithACommaIsOneRecipientAsTyped() {
        for typed in ["b@example.org", "björn@example.org"] {
            let (found, rest) = RecipientParser.split(typed + ",")
            #expect(found.map(\.email) == [typed])
            #expect(found.first?.name == nil)
            #expect(rest.isEmpty)
        }
    }

    // MARK: - The signature

    /// Picking another account puts its signature, as the engine gives it in HTML, in the marked
    /// signature's place; picking the first one again puts that one back.
    @Test func anotherAccountSwapsTheSignature() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("new", [
                "account": .string("a1"), "text": .string("\n\nAnna A\n"), "signature": .string("Anna A"),
                "signature_html": .string("<div>Anna A</div>"),
                "html": .string(#"<div><br></div><div><br></div><div id="Signature"><div>Anna A</div></div>"#)
            ])
            await writing.setSignature("Bo B", for: "a2", html: #"<div><b>Bo B</b></div>"#)
        }
        let model = try await rig.model(.new, accounts: [anna, bo], accountInView: "a1")
        let editor = FakeComposeEditor()
        model.editor = editor
        model.from = "a2"
        await model.signatureSwap?.value
        #expect(editor.signatures == [#"<div><b>Bo B</b></div>"#])
        model.from = "a1"
        await model.signatureSwap?.value
        #expect(editor.signatures == [#"<div><b>Bo B</b></div>"#, "<div>Anna A</div>"])
    }

    /// The new account's signature could not be had: the old one stays where it is, and choosing
    /// the account again asks the engine again.
    @Test func testSignatureFetchFailureRetried() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("new", [
                "account": .string("a1"), "text": .string("\n\nAnna A\n"), "signature": .string("Anna A"),
                "signature_html": .string("Anna A")
            ])
            await writing.setSignature("Bo B", for: "a2")
        }
        let model = try await rig.model(.new, accounts: [anna, bo], accountInView: "a1")
        let editor = FakeComposeEditor()
        model.editor = editor
        await rig.writing.setStartFailure("unavailable")
        model.from = "a2"
        await model.signatureSwap?.value
        #expect(editor.signatures.isEmpty)
        await rig.writing.setStartFailure(nil)
        model.from = "a1"
        await model.signatureSwap?.value
        model.from = "a2"
        await model.signatureSwap?.value
        #expect(editor.signatures == ["Bo B"])
    }

    // MARK: - The body

    /// A body the owner never edited goes as it started, byte for byte: the editor's own reading of
    /// it is never sent in its place.
    @Test func anUneditedBodyGoesAsItStarted() async throws {
        let start = #"<div>Hej <span style="color:#c00000">Bo</span></div><table><tr><td>Q1</td></tr></table>"#
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "subject": .string("Siffror"),
                "text": .string("Hej Bo\nQ1"), "html": .string(start)
            ])
        }
        let model = try await rig.model(.draft("m6"))
        #expect(model.bodyHTML == start)
        let editor = FakeComposeEditor()
        editor.content = EditorChange(html: "<div>Hej <span style=\"color: rgb(192, 0, 0);\">Bo</span></div>",
            hasContent: true, edited: false)
        model.editor = editor
        try await model.send()
        let write = try #require(await rig.writes().first)
        #expect(write["html"] == start)
        #expect(write["text"] == nil)
    }

    /// A body that started as text alone and was not edited goes back as that text.
    @Test func anUneditedTextBodyGoesAsText() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "text": .string("Hej Bo\nMvh")
            ])
        }
        let model = try await rig.model(.draft("m6"))
        #expect(model.bodyHTML == "<div>Hej Bo</div><div>Mvh</div>")
        try await model.send()
        let write = try #require(await rig.writes().first)
        #expect(write["text"] == "Hej Bo\nMvh")
        #expect(write["html"] == nil)
    }

    /// What was typed after the editor's last report goes with the send: the page is read once more.
    @Test func theLastTypingGoesWithASend() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.to = [address("bo@example.org")]
        let editor = FakeComposeEditor()
        model.editor = editor
        model.typed("<div>Hej</div>")
        editor.content = EditorChange(html: "<div>Hej Bo</div>", hasContent: true)
        try await model.send()
        #expect(await rig.writes().first?["html"] == "<div>Hej Bo</div>")
    }

    /// Closing right after typing, before the editor's report, keeps what was typed.
    @Test func theLastTypingGoesWithAClose() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        let editor = FakeComposeEditor()
        model.editor = editor
        editor.content = EditorChange(html: "<div>Hej Bo</div>", hasContent: true)
        try await model.close()
        #expect(await rig.writes().first?["html"] == "<div>Hej Bo</div>")
    }

    /// Closing after the editor went (a Mac window closed), its last reading is what is kept.
    @Test func theLastTypingGoesWithACloseAfterTheEditorWent() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.typed("<div>Hej</div>")
        model.editorGoing(Task { EditorChange(html: "<div>Hej Bo</div>", hasContent: true) })
        model.editor = nil
        try await model.close()
        #expect(await rig.writes().first?["html"] == "<div>Hej Bo</div>")
    }

    /// The editor says whether the body holds anything: text other than white space, or a picture.
    @Test func theBodysContentFollowsTheEditor() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.editorChanged(EditorChange(html: "<div><br></div>", hasContent: false))
        #expect(!model.hasContent)
        model.editorChanged(EditorChange(html: #"<img src="cid:a@example.org">"#, hasContent: true))
        #expect(model.hasContent)
    }

    /// The editor's selection is the model's, for the formatting bar.
    @Test func theSelectionIsTheEditors() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.editorSelected(EditorSelection(bold: true, list: .bullet))
        #expect(model.selection.bold)
        #expect(model.selection.list == .bullet)
    }

    // MARK: - Drafts opened again

    /// A reply kept as a draft opens again with the owner's part in the editor and the original
    /// under it; it is sent as the same draft.
    @Test func aDraftKeepsItsQuoteUnderTheEditor() async throws {
        let html = "<div>Utkast <a href=\"https://example.org/a\">här</a></div>"
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "subject": .string("Sv: Bild"),
                "text": .string("Utkast här"), "html": .string(html), "reply": .bool(true),
                "quote": .object(["header": .array([.string("Från: Bo")]), "text": .string("Hej Anna")])
            ])
        }
        let reopened = try await rig.model(.draft("m5"))
        #expect(reopened.bodyHTML == html)
        #expect(reopened.quoted?.text == "Hej Anna")
        #expect(reopened.purpose == .reply)
        reopened.typed("<div>Utkast, klart</div>")
        try await reopened.send()
        let write = try #require(await rig.writes().first)
        #expect(write["kind"] == "draft")
        #expect(write["id"] == "m5")
        #expect(write["html"] == "<div>Utkast, klart</div>")
        #expect(write["html"]?.contains("Hej Anna") == false, "the engine quotes, not the phone")
    }

    /// A draft whose text holds its own picture: the editor shows it by its content id, and the
    /// picture goes back with that id while the text still names it.
    @Test func aDraftsOwnPictureGoesBackWithItsContentID() async throws {
        let picture = "<img src=\"cid:pic1@example.org\">"
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "subject": .string("Bild"),
                "text": .string("Titta"), "html": .string("<div>Titta</div>" + picture),
                "files": .array([.object([
                    "index": .number(1), "name": .string("pic.png"), "type": .string("image/png"), "size": .number(3),
                    "content_id": .string("pic1@example.org")
                ])])
            ])
            await writing.setFile(1, name: "pic.png", type: "image/png", data: Data([1, 2, 3]))
        }
        let model = try await rig.model(.draft("m6"))
        #expect(model.inlinePictures["pic1@example.org"]?.data == Data([1, 2, 3]))
        model.typed("<div>Hej Bo</div><div>Titta</div>" + picture)
        try await model.send()
        let write = try #require(await rig.writes().first)
        let files = try #require(write["attachments"]?.data(using: .utf8))
        let list = try #require(try JSONSerialization.jsonObject(with: files) as? [[String: String]])
        #expect(list.map { $0["content_id"] } == ["pic1@example.org"])
    }

    /// A picture deleted from the text is not sent: nothing names it any more.
    @Test func aDeletedPictureIsNotSent() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"),
                "text": .string("Titta"), "html": .string("<div>Titta</div><img src=\"cid:pic1@example.org\">"),
                "files": .array([.object([
                    "index": .number(1), "name": .string("pic.png"), "type": .string("image/png"), "size": .number(3),
                    "content_id": .string("pic1@example.org")
                ])])
            ])
            await writing.setFile(1, name: "pic.png", type: "image/png", data: Data([1, 2, 3]))
        }
        let model = try await rig.model(.draft("m6"))
        model.typed("<div>Titta</div>")
        try await model.send()
        #expect(await rig.writes().first?["attachments"] == nil)
    }

    /// A photo goes in the text where the caret is: a file with a content id of its own, which the
    /// editor puts in and shows; with no editor it is attached as a file.
    @Test func aPhotoGoesInline() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        let editor = FakeComposeEditor()
        model.editor = editor
        #expect(model.attachShot(Data([0xFF, 0xD8, 1]), at: Date()) == nil)
        let file = try #require(model.attachments.first)
        let id = try #require(file.contentID)
        #expect(editor.pictures == [id])
        #expect(model.inlinePictures[CIDSchemeHandler.normalize(id)]?.data == Data([0xFF, 0xD8, 1]))

        let unshown = try await rig.model()
        #expect(unshown.attachShot(Data([0xFF, 0xD8, 1]), at: Date()) == nil)
        #expect(unshown.attachments.first?.contentID == nil)
    }

    /// Pictures pasted become files with content ids of their own, in order, which the editor shows.
    @Test func pastedPicturesGoInline() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="))
        let ids = await model.editorPasted(
            [.init(type: "image/png", data: png), .init(type: "image/png", data: png)], failed: ComposeModel.AttachFailures())
        #expect(ids.compactMap { $0 }.count == 2)
        #expect(model.attachments.compactMap(\.contentID) == ids.compactMap { $0 })
        #expect(model.attachments.allSatisfy { $0.type == "image/png" })
    }

    @Test func unfetchableDraftOrForwardDoesNotOpen() async throws {
        let rig = try await ComposeRig.make { await $0.setStartFailure("original_unavailable") }
        #expect(await rig.start(.draft("m7")) == nil)
        #expect(await rig.start(.forward("m7")) == nil)
    }

    /// A reply whose original can't be had opens all the same, without a quote, and says so.
    @Test func unfetchableReplyOpensWithoutQuote() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("reply", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "subject": .string("Re: Lång"),
                "unquoted": .bool(true), "reply": .bool(true)
            ])
        }
        let model = try await rig.model(.reply("m3"))
        #expect(model.originalNotQuoted)
        #expect(model.quoted == nil)
        #expect(model.to.map(\.email) == ["bo@example.org"])
    }

    // MARK: - Files

    /// A forward's files come from the original through the engine, count towards the limit, and go
    /// with the message.
    @Test func forwardedFilesComeFromTheOriginal() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("forward", [
                "account": .string("a1"), "subject": .string("Fw: Stor"),
                "files": .array([.object([
                    "index": .number(1), "name": .string("big.bin"), "type": .string("application/octet-stream"),
                    "size": .number(Double(80 << 10))
                ])])
            ])
            await writing.setFile(1, name: "big.bin", data: Data(count: 80 << 10))
        }
        let model = try await rig.model(.forward("m6"), limit: 100 << 10)
        #expect(await rig.commands("mail.attachment").map(\.params) == [["id": "m6", "index": "1"]])
        #expect(model.attachments.map(\.name) == ["big.bin"])
        #expect(!model.attach(MailAttachmentData(name: "more.bin", type: "application/octet-stream", data: Data(count: 30 << 10))))
        model.to = [address("carl@example.org")]
        try await model.send()
        let write = try #require(await rig.writes().first)
        let files = try #require(write["attachments"]?.data(using: .utf8))
        let list = try #require(try JSONSerialization.jsonObject(with: files) as? [[String: String]])
        #expect(list.map { $0["name"] } == ["big.bin"])
        #expect(list.first?["data"].flatMap { Data(base64Encoded: $0) }?.count == 80 << 10)
    }

    /// The quote's pictures count with the files (main's `attachmentBytes`): a file that would push
    /// the message past the limit with them is refused and said, not taken and the picture dropped
    /// unsaid at the write.
    @Test func theQuotesPicturesCountTowardsTheLimit() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("reply", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "reply": .bool(true),
                "quote": .object([
                    "header": .array([.string("Från: Bo")]), "text": .string("Se bilden"),
                    "pictures": .number(Double(40 << 10))
                ])
            ])
        }
        let model = try await rig.model(.reply("m1"), limit: 100 << 10)
        #expect(!model.attach(MailAttachmentData(name: "a.bin", type: "application/octet-stream", data: Data(count: 70 << 10))))
        #expect(model.attachments.isEmpty)
        #expect(model.attach(MailAttachmentData(name: "a.bin", type: "application/octet-stream", data: Data(count: 60 << 10))))
    }

    @Test func aForwardWhoseFileCannotBeReadDoesNotOpen() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("forward", [
                "account": .string("a1"),
                "files": .array([.object(["index": .number(0), "name": .string("a.pdf"), "type": .string("application/pdf"), "size": .number(4)])])
            ])
        }
        #expect(await rig.start(.forward("m6")) == nil)
    }

    /// What didn't fit is said once: taking it empties it.
    @Test func whatWasLeftOutIsSaidOnce() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("forward", ["account": .string("a1"), "left_out": .number(1)])
        }
        let model = try await rig.model(.forward("m6"))
        #expect(model.takeLeftOut().tooLarge == 1)
        #expect(model.takeLeftOut().isEmpty)
    }

    @Test func aFileIsAttachedOnlyWithinTheRoomLeft() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        let big = ComposeModel.maxAttachmentBytes - 10
        #expect(model.attach(MailAttachmentData(name: "a.bin", type: "application/octet-stream", data: Data(count: big))))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("attach-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(repeating: 0x41, count: 11).write(to: url)
        #expect(await model.attachFile(url, filename: "b.txt", mimeType: "text/plain") == .tooLarge)
        #expect(model.attachments.count == 1)
        try Data(repeating: 0x41, count: 10).write(to: url)
        #expect(await model.attachFile(url, filename: "b.txt", mimeType: "text/plain") == nil)
        #expect(model.attachments.map(\.name) == ["a.bin", "b.txt"])
        let missing = url.appendingPathExtension("gone")
        #expect(await model.attachFile(missing, filename: "c.txt", mimeType: "text/plain") == .unreadable)
        #expect(model.attachments.count == 2)
    }

    /// A file picked is read away from the main actor: a file slow to read (a pipe the main actor
    /// writes only once a reader has it open) leaves the screens free meanwhile.
    @Test func testAttachmentReadOffMain() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        let file = try SlowFile(Data(repeating: 0x41, count: 10))
        defer { file.remove() }
        let feeding = Task { try await file.feed() }
        let failed = await model.attachFiles([file.url])
        try await feeding.value
        #expect(file.fedByMain, "the main actor ran while the file was read")
        #expect(failed.isEmpty)
        #expect(model.attachments.map(\.data.count) == [10])
    }

    /// Send tapped while a picked file is still being read waits for it: the file goes with the
    /// message, never added to it after it went.
    @Test func testSendWaitsForAttachmentsBeingRead() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.to = [address("bo@example.org")]
        let file = try SlowFile(Data(repeating: 0x41, count: 10))
        defer { file.remove() }
        let attaching = Task { await model.attachFiles([file.url]) }
        try await waitUntil("the file being read") { model.attachmentsBeingRead > 0 }
        let sending = Task { try await model.send() }
        try await waitUntil("the send begun") { model.isSending || model.isFinished }
        try await file.feed()
        _ = await attaching.value
        try await sending.value
        let write = try #require(await rig.writes().first)
        #expect(write["send"] == "yes")
        #expect(write["attachments"] != nil, "the file went with the message")
        #expect(model.isFinished)
    }

    /// A file that comes after the message is finished is not added to it.
    @Test func testNothingIsAttachedToAFinishedMessage() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.discard()
        #expect(!model.attach(MailAttachmentData(name: "a.bin", type: "application/octet-stream", data: Data(count: 4))))
        #expect(model.attachments.isEmpty)
    }

    @Test func failedAttachmentsAreCountedTogether() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model(limit: 1_000)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("attach-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func file(_ name: String, _ bytes: Int) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data(repeating: 0x41, count: bytes).write(to: url)
            return url
        }
        var urls = [try file("big1.bin", 2_000), try file("big2.bin", 2_000), folder.appendingPathComponent("gone.bin")]
        for index in 0..<19 { urls.append(try file("small\(index).txt", 10)) }
        let failed = await model.attachFiles(urls)
        #expect(failed.tooLarge == 2)
        #expect(failed.unreadable == 1)
        #expect(failed.pastTheLimit == 2)
        #expect(model.attachments.count == 17)
    }
}
