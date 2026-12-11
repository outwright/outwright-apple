// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Testing

@testable import OutwrightUI

@MainActor private final class FakeProtectionUI: ProtectionUI {
    let protection: String
    var rank: Int?
    init(id: String = "fake", rank: Int? = nil) {
        protection = id
        self.rank = rank
    }
    /// How many times compose asked for the rank.
    private(set) var rankAsked = 0
    /// The accounts compose asked about, rank and message, in order.
    private(set) var accountsAsked: [String] = []
    func composeRank(for account: EngineAccount) -> Int? {
        rankAsked += 1
        accountsAsked.append(account.id)
        return rank
    }
    var answer = ComposeProtection(lockOn: true, mustAsk: true, recipients: [:])
    private(set) var asked: [[String]] = []
    /// When set, the answer follows the recipients: these have keys, the rest do not.
    var haveKeys: Set<String>?
    /// While closed, an answer waits until `open()`.
    var isGated = false
    /// Run as each question is asked (with how many have been), before it is answered.
    var onAsk: ((Int) -> Void)?
    /// The answers held, oldest first.
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// How many answers are held now.
    var held: Int { waiters.count }
    func open() {
        isGated = false
        let waking = waiters
        waiters = []
        for waiter in waking { waiter.resume() }
    }
    /// Lets the newest held answer go, keeping the gate closed for the rest.
    func openNewest() {
        guard let newest = waiters.popLast() else { return }
        newest.resume()
    }

    func compose(
        recipients: [MailAddress], account: EngineAccount, original: OriginalProtection?, ownerLock: Bool?,
        ownerSign: Bool?
    ) async -> ComposeProtection {
        asked.append(recipients.map(\.email))
        accountsAsked.append(account.id)
        onAsk?(asked.count)
        var result = answer
        // The owner's own signature choice is kept, as the engine keeps `sign`.
        if let ownerSign { result.signOn = ownerSign }
        if let haveKeys {
            result.recipients = Dictionary(
                uniqueKeysWithValues: recipients.map {
                    ($0.email.lowercased(), haveKeys.contains($0.email.lowercased()) ? RecipientKey.has : .none)
                })
        }
        if isGated { await withCheckedContinuation { waiters.append($0) } }
        return result
    }
    /// What each screen made was told to call once it changed something, newest last.
    private(set) var told: [ProtectionChanged] = []
    func keyImporter(for address: String, account: EngineAccount?, changed: @escaping ProtectionChanged) -> AnyView {
        told.append(changed)
        return AnyView(EmptyView())
    }
    func readingMarks(
        _ found: MessageProtection, sender: MailAddress, reverify: @escaping @MainActor () async -> Void
    ) -> AnyView { AnyView(EmptyView()) }
    func personSection(for address: String, changed: @escaping ProtectionChanged) -> AnyView {
        told.append(changed)
        return AnyView(EmptyView())
    }
    func accountSetup(for account: EngineAccount, changed: @escaping ProtectionChanged) -> AnyView? {
        told.append(changed)
        return nil
    }
}

/// A screen of the protection that compose opens.
enum ComposeProtectionScreen: CaseIterable { case setup, personKey, keyImporter }

@MainActor @Suite struct ComposeProtectionTests {
    private typealias MailAddress = OutwrightClient.MailAddress

    private func make(
        _ ui: (any ProtectionUI)?, protection: ComposeProtection?, to: [String] = ["bo@example.org", "Cy@example.org"],
        _ build: (FakeWriting) async -> Void = { _ in }
    ) async throws -> (ComposeModel, ComposeRig) {
        let rig = try await ComposeRig.make(build)
        let model = try await rig.model(protectionUI: ui)
        model.to = to.map { MailAddress(name: nil, email: $0) }
        model.protection = protection
        return (model, rig)
    }

    private let keys = ["bo@example.org": RecipientKey.has, "cy@example.org": .changed]

    @Test func lockOnSendsEncrypted() async throws {
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: true, mustAsk: true, recipients: keys))
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "both")
        #expect(await rig.lastProtect()?.chosen == false)
    }

    @Test func keylessRecipientWithMustAskThrows() async throws {
        var recipients = keys
        recipients["cy@example.org"] = RecipientKey.none
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: true, mustAsk: true, recipients: recipients))
        await #expect(throws: ComposeError.needsProtectionChoice(missing: [MailAddress(name: nil, email: "Cy@example.org")])) {
            try await model.send()
        }
        #expect(!model.isFinished)
        #expect(model.draftID == nil)
        #expect(await rig.writes().isEmpty)
    }

    /// Plain chosen goes plain, with the owner's yes, so the engine does not ask again.
    @Test func sendPlainGoesPlainWithTheOwnersYes() async throws {
        var recipients = keys
        recipients["cy@example.org"] = RecipientKey.looking
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: true, mustAsk: true, recipients: recipients))
        try await model.send(choice: .sendPlain)
        let sent = try #require(await rig.lastProtect())
        #expect(sent.protect == "none")
        #expect(sent.chosen)
    }

    @Test func removeKeylessDropsThemAndEncrypts() async throws {
        var recipients = keys
        recipients["cy@example.org"] = RecipientKey.none
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: true, mustAsk: true, recipients: recipients))
        try await model.send(choice: .removeKeyless)
        #expect(model.to.map(\.email) == ["bo@example.org"])
        #expect(await rig.writes().last?["to"] == "bo@example.org")
        let sent = try #require(await rig.lastProtect())
        #expect(sent.protect == "both")
        #expect(!sent.chosen)
    }

    @Test func removingEveryoneSendsNothing() async throws {
        let none = ["bo@example.org": RecipientKey.none]
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: true, mustAsk: true, recipients: none),
            to: ["bo@example.org"])
        await #expect(throws: ComposeError.noRecipients) { try await model.send(choice: .removeKeyless) }
        #expect(model.to.map(\.email) == ["bo@example.org"])
        #expect(await rig.writes().isEmpty)
    }

    @Test func lockOffSendsPlain() async throws {
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: false, mustAsk: false, recipients: [:]))
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "none")
    }

    /// The owner turned the lock off: that is the owner's word, so the engine does not ask again.
    @Test func lockTurnedOffByTheOwnerCarriesTheYes() async throws {
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: true, mustAsk: true, recipients: keys)
        ) { await $0.setAsksUnencrypted(true) }
        model.toggleLock()
        try await model.send()
        let sent = try #require(await rig.lastProtect())
        #expect(sent.protect == "none")
        #expect(sent.chosen)
        #expect(model.isFinished)
    }

    // MARK: - Signed, not encrypted

    @Test func lockOffWithSignSendsSigned() async throws {
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: false, mustAsk: false, recipients: [:], signOn: true))
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "sign")
    }

    /// Plain chosen for keyless recipients goes signed.
    @Test func plainChosenWithSignIsSigned() async throws {
        var recipients = keys
        recipients["cy@example.org"] = RecipientKey.none
        let (model, rig) = try await make(
            FakeProtectionUI(),
            protection: ComposeProtection(lockOn: true, mustAsk: true, recipients: recipients, signOn: true))
        try await model.send(choice: .sendPlain)
        let sent = try #require(await rig.lastProtect())
        #expect(sent.protect == "sign")
        #expect(sent.chosen)
    }

    /// A lock that is only a wish, with someone keyless: the message goes signed instead.
    @Test func wishedLockWithAKeylessRecipientSigns() async throws {
        var recipients = keys
        recipients["cy@example.org"] = RecipientKey.none
        let (model, rig) = try await make(
            FakeProtectionUI(),
            protection: ComposeProtection(lockOn: true, mustAsk: false, recipients: recipients, signOn: true))
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "sign")
    }

    /// An account that can't protect can't sign either: the message goes as it is.
    @Test func accountThatCannotProtectDoesNotSign() async throws {
        let (model, rig) = try await make(
            FakeProtectionUI(),
            protection: ComposeProtection(lockOn: false, mustAsk: false, recipients: [:], canProtect: false, signOn: true))
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "none")
    }

    @Test func toggleSignIsTheOwnersChoice() async throws {
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: false, mustAsk: false, recipients: [:], signOn: true))
        model.toggleSign()
        #expect(model.protection?.signOn == false)
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "none")
    }

    /// Turning signing off is a change: ✕ asks, and the draft kept says so.
    @Test func testTurningSignOffIsAChange() async throws {
        let (model, _) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: false, mustAsk: false, recipients: [:], signOn: true),
            to: [])
        #expect(!model.hasChanges)
        model.toggleSign()
        #expect(model.hasChanges)
        #expect(model.closeChoice == .ask)
    }

    @Test func calendarReplyNeverProtected() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "subject": .string("Accepted"),
                "calendar": .bool(true), "protect": .string("both")
            ])
        }
        let model = try await rig.model(.draft("m4"), protectionUI: FakeProtectionUI())
        model.protection = ComposeProtection(
            lockOn: true, mustAsk: true, recipients: ["bo@example.org": RecipientKey.none])
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "none")
    }

    /// Without the build's protection the engine decides: nothing is asked for.
    @Test func noProtectionUILeavesItToTheEngine() async throws {
        let (model, rig) = try await make(nil, protection: nil)
        model.protection = ComposeProtection(
            lockOn: true, mustAsk: true, recipients: ["bo@example.org": RecipientKey.none])
        try await model.send()
        let sent = try #require(await rig.lastProtect())
        #expect(sent.protect == nil)
        #expect(!sent.chosen)
    }

    @Test func toggleLockFlipsItAndNoteOwnerChoice() async throws {
        let (model, _) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: false, mustAsk: false, recipients: [:]))
        model.toggleLock()
        #expect(model.protection?.lockOn == true)
        #expect(model.protection?.mustAsk == true)
        model.toggleLock()
        #expect(model.protection?.lockOn == false)
    }

    @Test func refreshAsksAgainWithTheRecipients() async throws {
        let ui = FakeProtectionUI()
        ui.answer = ComposeProtection(lockOn: true, mustAsk: false, recipients: keys)
        let (model, _) = try await make(ui, protection: nil)
        await model.refreshProtection()
        #expect(ui.asked == [["bo@example.org", "Cy@example.org"]])
        #expect(model.protection == ui.answer)
    }

    @Test func keptLockedDraftIsKeptEncrypted() async throws {
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: true, mustAsk: true, recipients: keys))
        model.toggleLock()
        model.toggleLock()
        try await model.close()
        let kept = try #require(await rig.lastProtect())
        #expect(kept.protect == "both")
        #expect(!kept.chosen)
    }

    /// Kept while the protection's answer is unknown: what the draft was kept with stays.
    @Test func keepingWhileTheAnswerIsUnknownLeavesWhatWasKept() async throws {
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: true, mustAsk: true, recipients: keys))
        try await model.keep()
        #expect(await rig.lastProtect()?.protect == "both")
        model.protection = nil
        model.subject = "changed"
        try await model.keep()
        let writes = await rig.writes()
        #expect(writes.count == 2)
        #expect(writes.last?["kind"] == "draft")
        #expect(writes.last?["protect"] == nil)
    }

    @Test func reopenedLockedDraftAsksAboutKeylessRecipients() async throws {
        let ui = FakeProtectionUI()
        ui.haveKeys = ["bo@example.org"]
        ui.answer.mustAsk = false
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org", "Cy@example.org"),
                "protect": .string("both")
            ])
        }
        let again = try await rig.model(.draft("m5"), protectionUI: ui)
        await again.refreshProtection()
        await #expect(throws: ComposeError.needsProtectionChoice(missing: [MailAddress(name: nil, email: "Cy@example.org")])) {
            try await again.send()
        }
    }

    /// A draft kept to be signed only comes back signed, not locked: Send doesn't ask about keys.
    @Test func reopenedSignedDraftIsNotLocked() async throws {
        let ui = FakeProtectionUI()
        ui.haveKeys = ["bo@example.org"]
        ui.answer = ComposeProtection(lockOn: false, mustAsk: false, recipients: [:], signOn: true)
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "protect": .string("sign")
            ])
        }
        let again = try await rig.model(.draft("m5"), protectionUI: ui)
        #expect(again.ownerLock == nil)
        await again.refreshProtection()
        try await again.send()
        #expect(await rig.lastProtect()?.protect == "sign")
    }

    /// A draft the owner signed for someone without a key comes back signed, though signing would
    /// not start on for them: the owner's choice is kept, and so is the line warning about it.
    @Test func reopenedSignedDraftToSomeoneWithoutAKeyStaysSigned() async throws {
        let ui = FakeProtectionUI()
        ui.haveKeys = []
        ui.answer = ComposeProtection(lockOn: false, mustAsk: false, recipients: [:], signOn: false)
        ui.answer.signatureNeedsKey = true
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("cy@example.org"), "protect": .string("sign")
            ])
        }
        let again = try await rig.model(.draft("m5"), protectionUI: ui)
        await again.refreshProtection()
        #expect(again.protectionNote() == .signedToKeyless)
        try await again.send()
        #expect(await rig.lastProtect()?.protect == "sign")
    }

    /// Encrypted stays encrypted with signing on: the signature is inside.
    @Test func encryptedWithSignIsStillBoth() async throws {
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(lockOn: true, mustAsk: false, recipients: keys, signOn: true))
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "both")
    }

    /// No answer from the protection: the owner is asked, and plain goes signed while signing is on.
    @Test func unansweredSendPlainKeepsTheSignature() async throws {
        let ui = FakeProtectionUI()
        let (model, rig) = try await make(
            ui, protection: ComposeProtection(lockOn: false, mustAsk: false, recipients: keys, signOn: true))
        // Every answer comes for recipients that changed meanwhile, so none is taken.
        ui.onAsk = { count in model.cc.append(MailAddress(name: nil, email: "c\(count)@example.org")) }
        try await model.send(afterLookupOf: [:], choice: .sendPlain)
        #expect(await rig.lastProtect()?.protect == "sign")
    }

    /// No answer, where a signature needs the recipient's key: what came for earlier recipients says
    /// nothing of these, so it goes unsigned unless the owner signed it.
    @Test func unansweredSendPlainSignsForSomeoneWithoutAKeyOnlyOnTheOwnersWord() async throws {
        for ownerSigns in [false, true] {
            let ui = FakeProtectionUI()
            var earlier = ComposeProtection(lockOn: false, mustAsk: false, recipients: keys, signOn: !ownerSigns)
            earlier.signatureNeedsKey = true
            let (model, rig) = try await make(ui, protection: earlier)
            if ownerSigns { model.toggleSign() }
            ui.onAsk = { count in model.cc.append(MailAddress(name: nil, email: "c\(count)@example.org")) }
            try await model.send(afterLookupOf: [:], choice: .sendPlain)
            #expect(await rig.lastProtect()?.protect == (ownerSigns ? "sign" : "none"))
        }
    }

    /// Sending without encryption while signed, where a signature needs the recipient's key: the
    /// question says the mail may show as an attachment.
    @Test func sendingPlainSignedToSomeoneWithoutAKeyIsSaid() async throws {
        var state = ComposeProtection(lockOn: true, mustAsk: true, recipients: keys, signOn: true)
        state.signatureNeedsKey = true
        let (model, _) = try await make(FakeProtectionUI(), protection: state)
        #expect(model.plainSignedNeedsKeys)
        model.toggleSign()
        #expect(!model.plainSignedNeedsKeys)
        state.signatureNeedsKey = false
        let (smime, _) = try await make(FakeProtectionUI(), protection: state)
        #expect(!smime.plainSignedNeedsKeys)
    }

    @Test func aLateAnswerIsDropped() async throws {
        let ui = FakeProtectionUI()
        ui.isGated = true
        ui.answer = ComposeProtection(lockOn: false, mustAsk: false, recipients: [:])
        let (model, _) = try await make(ui, protection: ComposeProtection(lockOn: false, mustAsk: false, recipients: [:]))
        let late = Task { await model.refreshProtection() }
        // The owner turns the lock on while the question is asked and its answer held back.
        try await waitUntil { !ui.asked.isEmpty }
        model.toggleLock()
        ui.open()
        _ = await late.value
        #expect(model.protection?.lockOn == true)
    }

    /// Two questions about the same recipients, the first answered last: the message keeps the second's
    /// answer, as it is the newer.
    @Test func anOlderAnswerForTheSameRecipientsIsDropped() async throws {
        let ui = FakeProtectionUI()
        ui.isGated = true
        let (model, _) = try await make(ui, protection: nil, to: ["bo@example.org"])
        ui.answer = ComposeProtection(lockOn: true, mustAsk: true, recipients: ["bo@example.org": RecipientKey.none])
        let older = Task { await model.refreshProtection() }
        try await waitUntil("the question held") { ui.held == 1 }
        ui.answer = ComposeProtection(lockOn: true, mustAsk: true, recipients: ["bo@example.org": .has])
        let newer = Task { await model.refreshProtection() }
        try await waitUntil("the question held") { ui.held == 2 }
        ui.openNewest()
        _ = await newer.value
        #expect(model.protection?.recipients["bo@example.org"] == .has)
        ui.open()
        _ = await older.value
        #expect(model.protection?.recipients["bo@example.org"] == .has)
    }

    /// Each screen of the protection compose opens is told to call compose's `protectionChanged`: once it
    /// does, the message asks the protection again and shows its answer.
    @Test(arguments: ComposeProtectionScreen.allCases)
    func aScreenComposeOpensTellsTheMessage(_ screen: ComposeProtectionScreen) async throws {
        let ui = FakeProtectionUI()
        ui.haveKeys = []
        let (model, _) = try await make(ui, protection: nil, to: ["bo@example.org"])
        await model.refreshProtection()
        #expect(model.protection?.recipients["bo@example.org"] == RecipientKey.none)
        switch screen {
        case .setup: _ = model.accountSetup
        case .personKey: _ = model.personKeySection(for: "bo@example.org")
        case .keyImporter: _ = model.keyImporter(for: "bo@example.org")
        }
        let changed = try #require(ui.told.last)
        ui.haveKeys = ["bo@example.org"]
        await changed()
        #expect(model.protection?.recipients["bo@example.org"] == .has)
    }

    @Test func typedRecipientsAreLookedUpBeforeSending() async throws {
        let ui = FakeProtectionUI()
        ui.haveKeys = ["bo@example.org", "dee@example.org"]
        let (model, rig) = try await make(
            ui, protection: ComposeProtection(lockOn: true, mustAsk: true, recipients: [:]), to: ["bo@example.org"])
        try await model.send(afterLookupOf: [.to: "dee@example.org"], choice: .removeKeyless)
        #expect(await rig.writes().last?["to"] == "bo@example.org, dee@example.org")
        #expect(await rig.lastProtect()?.protect == "both")
        #expect(model.to.map(\.email) == ["bo@example.org", "dee@example.org"])
    }

    /// What was typed after the editor's last report goes with a send that looks the recipients up
    /// first, as with any other send.
    @Test func theLastTypingGoesWithASendAfterLookup() async throws {
        let ui = FakeProtectionUI()
        ui.haveKeys = ["bo@example.org"]
        let (model, rig) = try await make(
            ui, protection: ComposeProtection(lockOn: false, mustAsk: false, recipients: [:]), to: ["bo@example.org"])
        let editor = FakeComposeEditor()
        model.editor = editor
        model.typed("<div>Hej</div>")
        editor.content = EditorChange(html: "<div>Hej Bo</div>", hasContent: true)
        try await model.send(afterLookupOf: [:])
        #expect(await rig.writes().last?["html"] == "<div>Hej Bo</div>")
    }

    @Test func failedSendAfterLookupAddsTypedRecipientsOnlyOnce() async throws {
        let ui = FakeProtectionUI()
        ui.haveKeys = ["bo@example.org", "dee@example.org"]
        let (model, _) = try await make(
            ui, protection: ComposeProtection(lockOn: true, mustAsk: true, recipients: [:]), to: ["bo@example.org"]
        ) { await $0.failWrites(["server_failed"]) }
        await #expect(throws: ComposeError.store) {
            try await model.send(afterLookupOf: [.to: "dee@example.org"])
        }
        #expect(model.to.map(\.email) == ["bo@example.org"])
        try await model.send(afterLookupOf: [.to: "dee@example.org"])
        #expect(model.to.map(\.email) == ["bo@example.org", "dee@example.org"])
    }

    @Test func overlappingSendsRunOnce() async throws {
        let ui = FakeProtectionUI()
        ui.isGated = true
        ui.haveKeys = ["bo@example.org", "cy@example.org"]
        let (model, rig) = try await make(ui, protection: ComposeProtection(lockOn: true, mustAsk: true, recipients: [:]))
        let first = Task { try await model.send(afterLookupOf: [:]) }
        // The gate opens however the test ends, so a send waiting on it ends too.
        defer { ui.open() }
        try await waitUntil("the first send begun") { model.isSending }
        let second = try await ended("the second send refused") { try await model.send(afterLookupOf: [:]) }
        #expect(throws: ComposeError.alreadySending) { try second.get() }
        ui.open()
        try await first.value
        #expect(ui.asked.count == 1)
        #expect(!model.isSending)
        #expect(model.isFinished)
        #expect(await rig.writes().count == 1)
    }

    // MARK: - Protected originals and drafts

    /// A reply kept before the protection has answered, to a message that was decrypted, already asks to
    /// be protected: it never reaches the server's Drafts in the clear.
    @Test func replyToDecryptedMailKeptBeforeTheAnswerIsProtected() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("reply", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "original": .string("decrypted")
            ])
        }
        let model = try await rig.model(.reply("m7"), protectionUI: FakeProtectionUI())
        #expect(model.protection == nil)
        model.typed("<div>Agreed.</div>")
        try await model.keep()
        let kept = try #require(await rig.lastProtect())
        #expect(kept.protect == "both")
        #expect(!kept.chosen)
    }

    /// A reply to a protected message that could not be opened is treated as one to a decrypted
    /// message: kept protected, and the protection is told the original was protected.
    @Test func replyToProtectedMailNotOpenedIsProtected() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("reply", ["account": .string("a1"), "original": .string("failed")])
        }
        let model = try await rig.model(.reply("m7"), protectionUI: FakeProtectionUI())
        model.typed("<div>Agreed.</div>")
        try await model.keep()
        #expect(await rig.lastProtect()?.protect == "both")
        #expect(model.original == .failed)
    }

    /// A draft that the server held encrypted and that was opened decrypted is locked again.
    @Test func draftOpenedDecryptedIsLocked() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "original": .string("decrypted"),
                "protect": .string("none")
            ])
        }
        let model = try await rig.model(.draft("m3"), protectionUI: FakeProtectionUI())
        #expect(model.ownerLock == true)
        model.subject = "Changed"
        try await model.keep()
        #expect(await rig.lastProtect()?.protect == "both")
    }

    /// When the protection cannot protect from the account (it has no key of its own yet) and the
    /// message must ask, Send stops with a reason of its own; the owner may send it unprotected.
    @Test func protectionUnavailableStopsSendAndOffersPlain() async throws {
        let (model, rig) = try await make(
            FakeProtectionUI(),
            protection: ComposeProtection(lockOn: false, mustAsk: true, recipients: keys, canProtect: false))
        await #expect(throws: ComposeError.protectionUnavailable) { try await model.send() }
        #expect(!model.isFinished)
        try await model.send(choice: .sendPlain)
        let sent = try #require(await rig.lastProtect())
        #expect(sent.protect == "none")
        #expect(sent.chosen)
    }

    /// Without the question, a protection that cannot protect asks for nothing: the message goes as it is.
    @Test func protectionUnavailableWithoutMustAskSendsPlain() async throws {
        let (model, rig) = try await make(
            FakeProtectionUI(),
            protection: ComposeProtection(lockOn: false, mustAsk: false, recipients: keys, canProtect: false))
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "none")
    }

    /// An answer dropped because the recipients changed while it was asked is asked for again, so
    /// Send never goes by the answer for the recipients before.
    @Test func sendAsksAgainWhenTheAnswerWasForOtherRecipients() async throws {
        let ui = FakeProtectionUI()
        ui.answer = ComposeProtection(lockOn: false, mustAsk: false, recipients: [:])
        let (model, rig) = try await make(ui, protection: ComposeProtection(lockOn: true, mustAsk: true, recipients: [:]))
        ui.onAsk = { count in if count == 1 { model.cc.append(MailAddress(name: nil, email: "dee@example.org")) } }
        try await model.send(afterLookupOf: [:])
        #expect(ui.asked.count == 2)
        #expect(model.isFinished)
        #expect(await rig.lastProtect()?.protect == "none")
    }

    /// Recipients that keep changing while the protection is asked: after a few tries the answer is
    /// unknown, and Send asks the owner.
    @Test func sendWithNoAnswerForTheRecipientsAsks() async throws {
        let ui = FakeProtectionUI()
        ui.answer = ComposeProtection(lockOn: false, mustAsk: false, recipients: [:])
        let (model, _) = try await make(ui, protection: ComposeProtection(lockOn: false, mustAsk: false, recipients: [:]))
        ui.onAsk = { count in model.cc.append(MailAddress(name: nil, email: "p\(count)@example.org")) }
        await #expect(throws: ComposeError.self) { try await model.send(afterLookupOf: [:]) }
        #expect(ui.asked.count == 3)
        #expect(!model.isFinished)
        #expect(model.protection?.mustAsk == true)
    }

    // MARK: - A kept draft reopens as it was kept

    private func keptDraft(_ protect: String, canProtect: Bool) async throws -> (ComposeModel, ComposeRig) {
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "subject": .string("S"),
                "text": .string("Hi"), "protect": .string(protect)
            ])
        }
        let ui = FakeProtectionUI()
        ui.answer = ComposeProtection(
            lockOn: false, mustAsk: false, recipients: ["bo@example.org": .has], canProtect: canProtect,
            signOn: false, signsSeparately: true)
        let model = try await rig.model(.draft("m8"), protectionUI: ui)
        await model.refreshProtection()
        return (model, rig)
    }

    /// The kind is read as the draft opens: what this model keeps it with since does not change how
    /// it reopened.
    @Test func keptKindIsReadWhenTheDraftOpens() async throws {
        let (model, rig) = try await keptDraft("encrypt", canProtect: true)
        #expect(model.protection?.signOn == false)
        model.toggleSign()
        model.subject = "Changed"
        try await model.keep()
        #expect(await rig.lastProtect()?.protect == "both")
        model.ownerSign = nil
        await model.refreshProtection()
        #expect(model.protection?.signOn == false)
    }

    @Test func keptEncryptedAndSignedReopensSigned() async throws {
        let (model, rig) = try await keptDraft("both", canProtect: true)
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "both")
    }

    @Test func keptEncryptUnsignedStaysUnsignedWhenKeptAgain() async throws {
        let (model, rig) = try await keptDraft("encrypt", canProtect: true)
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "encrypt")
    }

    @Test func keptEncryptUnsignedStaysUnsignedWhenTheAccountCannotProtect() async throws {
        let (model, rig) = try await keptDraft("encrypt", canProtect: false)
        model.draftWasProtected = true
        model.subject = "Changed"
        try await model.keep()
        #expect(await rig.lastProtect()?.protect == "encrypt")
    }

    // MARK: - Which protection, encrypting without signing

    private func lockedModel(_ screens: [any ProtectionUI]) async throws -> (ComposeModel, ComposeRig) {
        let rig = try await ComposeRig.make()
        let model = try await rig.model(protectionScreens: screens)
        model.to = [MailAddress(name: nil, email: "bo@example.org")]
        model.protection = ComposeProtection(
            lockOn: true, mustAsk: true, recipients: ["bo@example.org": .has])
        return (model, rig)
    }

    @Test func composeUsesHighestRankedProtection() async throws {
        let (model, _) = try await lockedModel([
            FakeProtectionUI(id: "one", rank: 1), FakeProtectionUI(id: "two", rank: 2)])
        #expect(model.protectionUI?.protection == "two")
    }

    /// Which protection compose uses is asked once per account it is from, not on each look.
    @Test func theProtectionIsChosenOncePerAccount() async throws {
        let rig = try await ComposeRig.make()
        let one = FakeProtectionUI(id: "one", rank: 1)
        let model = try await rig.model(accounts: [ComposeRig.anna, ComposeRig.bo], protectionScreens: [one])
        for _ in 0..<5 { _ = model.protectionUI }
        #expect(one.rankAsked == 1)
        model.from = "a2"
        for _ in 0..<5 { _ = model.protectionUI }
        #expect(one.rankAsked == 2)
    }

    /// A message from one of the account's extra addresses is protected as that address: the
    /// protection is asked about the address's own keys and settings, and chosen again for it.
    @Test func theProtectionFollowsTheChosenAddress() async throws {
        let rig = try await ComposeRig.make()
        let one = FakeProtectionUI(id: "one", rank: 1)
        let anna = ComposeAccount(
            id: "a1", name: "Anna", email: "anna@example.org", senders: [EngineSender(address: "Info@example.org")])
        let model = try await rig.model(accounts: [anna], accountInView: "a1", protectionScreens: [one])
        model.to = [MailAddress(name: nil, email: "bo@example.org")]
        await model.refreshProtection()
        #expect(one.accountsAsked.last == "a1")
        model.choose(ComposeSender(account: "a1", address: "Info@example.org"))
        await model.signatureSwap?.value
        await model.refreshProtection()
        #expect(model.modelAccount?.id == "a1/info@example.org")
        #expect(model.modelAccount?.address == "Info@example.org")
        #expect(one.accountsAsked.suffix(2) == ["a1/info@example.org", "a1/info@example.org"])
    }

    /// An answer asked for one address and come after the owner chose another is dropped.
    @Test func anAnswerForTheLastAddressIsDropped() async throws {
        let rig = try await ComposeRig.make()
        let one = FakeProtectionUI(id: "one", rank: 1)
        let anna = ComposeAccount(
            id: "a1", name: "Anna", email: "anna@example.org", senders: [EngineSender(address: "info@example.org")])
        let model = try await rig.model(accounts: [anna], accountInView: "a1", protectionScreens: [one])
        model.to = [MailAddress(name: nil, email: "bo@example.org")]
        one.isGated = true
        let asking = Task { await model.refreshProtection() }
        try await waitUntil { !one.asked.isEmpty }
        model.choose(ComposeSender(account: "a1", address: "info@example.org"))
        one.open()
        #expect(await asking.value == false)
    }

    @Test func composeFallsBackToFirstWhenNoneSetUp() async throws {
        let (model, _) = try await lockedModel([FakeProtectionUI(id: "one"), FakeProtectionUI(id: "two")])
        #expect(model.protectionUI?.protection == "one")
    }

    @Test func lockWithoutSignGivesEncryptWhenSignsSeparately() async throws {
        let (model, rig) = try await lockedModel([FakeProtectionUI()])
        model.protection?.signsSeparately = true
        model.protection?.signOn = false
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "encrypt")
    }

    @Test func lockWithSignGivesBothWhenSignsSeparately() async throws {
        let (model, rig) = try await lockedModel([FakeProtectionUI()])
        model.protection?.signsSeparately = true
        model.protection?.signOn = true
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "both")
    }

    /// A protection that can sign from the account but not encrypt: the lock stays off, and
    /// signing goes on.
    @Test func aProtectionThatOnlySignsLeavesTheLockOff() async throws {
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(
                lockOn: false, mustAsk: false, recipients: keys, canEncrypt: false, signOn: true, signsSeparately: true))
        model.toggleLock()
        #expect(model.protection?.lockOn == false)
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "sign")
    }

    /// One that must ask (an answer to encrypted mail) stops at Send and goes, signed, only once the
    /// owner chose to send it unencrypted.
    @Test func aProtectionThatOnlySignsStopsWhereItMustAsk() async throws {
        let (model, rig) = try await make(
            FakeProtectionUI(), protection: ComposeProtection(
                lockOn: false, mustAsk: true, recipients: keys, canEncrypt: false, signOn: true, signsSeparately: true))
        await #expect(throws: ComposeError.protectionUnavailable) { try await model.send() }
        try await model.send(choice: .sendPlain)
        let sent = try #require(await rig.lastProtect())
        #expect(sent.protect == "sign")
        #expect(sent.chosen)
    }

    @Test func lockWithoutSignGivesBothWhenSigningIsPartOfLock() async throws {
        let (model, rig) = try await lockedModel([FakeProtectionUI()])
        model.protection?.signOn = false
        try await model.send()
        #expect(await rig.lastProtect()?.protect == "both")
    }
}

/// What the line under the subject says the lock does: what Send then does.
@MainActor
@Suite struct ComposeProtectionNoteTests {
    private let anna = OutwrightClient.MailAddress(name: nil, email: "Anna@example.org")
    private let bo = OutwrightClient.MailAddress(name: nil, email: "bo@example.org")

    private func note(
        _ state: ComposeProtection?, _ recipients: [OutwrightClient.MailAddress], fromStart: Bool = false, ownerLock: Bool? = nil
    ) -> ProtectionNote? {
        ComposeModel.note(state, recipients: recipients, protectedFromStart: fromStart, ownerLock: ownerLock)
    }

    @Test func lockOnWithEveryRecipientKeyedIsEncrypted() {
        let state = ComposeProtection(
            lockOn: true, mustAsk: false, recipients: ["anna@example.org": .has, "bo@example.org": .has])
        #expect(note(state, [anna, bo]) == .encrypted)
    }

    /// Encrypted to a key that is not the one used before: the line says so.
    @Test func changedKeyIsNoted() {
        let state = ComposeProtection(
            lockOn: true, mustAsk: false, recipients: ["anna@example.org": .has, "bo@example.org": .changed])
        #expect(note(state, [anna, bo]) == .keyChanged)
    }

    /// Send asks about a recipient without a key when the lock must ask.
    @Test func keylessRecipientWhenAskingSaysNotEveryone() {
        let state = ComposeProtection(
            lockOn: true, mustAsk: true, recipients: ["anna@example.org": .has, "bo@example.org": .none])
        #expect(note(state, [anna, bo]) == .notEveryone)
    }

    /// Without the question the lock is only a wish: Send sends it as it is, and no line shows.
    @Test func keylessRecipientWithoutAskingShowsNothing() {
        let state = ComposeProtection(
            lockOn: true, mustAsk: false, recipients: ["anna@example.org": .has, "bo@example.org": .none])
        #expect(note(state, [anna, bo]) == nil)
    }

    /// A key being looked up, or a recipient not yet asked about (just added, or still typed), is
    /// not known yet: nothing is promised.
    @Test func keyNotYetKnownIsChecking() {
        let state = ComposeProtection(lockOn: true, mustAsk: false, recipients: ["anna@example.org": .looking])
        #expect(note(state, [anna]) == .checking)
        let answered = ComposeProtection(lockOn: true, mustAsk: false, recipients: ["anna@example.org": .has])
        #expect(note(answered, [anna, bo]) == .checking)
    }

    /// Ordinary mail, signed or not, gets no line.
    @Test func signedLineIsNotShownForAPlainSignedMessage() {
        let signed = ComposeProtection(lockOn: false, mustAsk: false, recipients: [:], signOn: true)
        #expect(note(signed, [anna]) == nil)
        let plain = ComposeProtection(lockOn: false, mustAsk: false, recipients: ["anna@example.org": .has])
        #expect(note(plain, [anna]) == nil)
    }

    /// Whenever Send would stop because the account can't encrypt, the line says so beforehand,
    /// whether the lock shows on or not.
    @Test func noteShowsWhenSendWouldStop() {
        let asking = ComposeProtection(lockOn: false, mustAsk: true, recipients: [:], canProtect: false)
        #expect(note(asking, [anna]) == .cannotProtect)
        let locked = ComposeProtection(lockOn: true, mustAsk: true, recipients: [:], canProtect: false)
        #expect(note(locked, [anna]) == .cannotProtect)
        let wish = ComposeProtection(lockOn: false, mustAsk: false, recipients: [:], canProtect: false)
        #expect(note(wish, [anna], fromStart: true) == .cannotProtect)
        // The owner turned the lock off: Send doesn't stop, and no line shows.
        #expect(note(asking, [anna], ownerLock: false) == nil)
        let off = ComposeProtection(lockOn: false, mustAsk: false, recipients: [:], canProtect: false)
        #expect(note(off, [anna]) == nil)
    }

    /// Signed to someone without a key, where the protection's signature needs one: the line warns
    /// that the mail may show as an attachment. Not for a protection everyone reads (S/MIME), not
    /// unsigned, and not while it goes encrypted.
    @Test func signedToSomeoneWithoutAKeyIsNoted() {
        let keys: [String: RecipientKey] = ["anna@example.org": .has, "bo@example.org": .none]
        var signed = ComposeProtection(lockOn: false, mustAsk: false, recipients: keys, signOn: true)
        signed.signatureNeedsKey = true
        #expect(note(signed, [anna, bo]) == .signedToKeyless)
        #expect(note(signed, [anna]) == nil)
        var wish = signed
        wish.lockOn = true
        #expect(note(wish, [anna, bo]) == .signedToKeyless)
        var signOnly = signed
        signOnly.canEncrypt = false
        #expect(note(signOnly, [anna, bo]) == .signedToKeyless)
        var unsigned = signed
        unsigned.signOn = false
        #expect(note(unsigned, [anna, bo]) == nil)
        var everyoneReads = signed
        everyoneReads.signatureNeedsKey = false
        #expect(note(everyoneReads, [anna, bo]) == nil)
        var asking = wish
        asking.mustAsk = true
        #expect(note(asking, [anna, bo]) == .notEveryone)
    }

    @Test func noProtectionNoLine() {
        #expect(note(nil, [anna]) == nil)
    }
}
