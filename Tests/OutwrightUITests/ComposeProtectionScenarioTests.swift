// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Testing

@testable import OutwrightUI

/// The build's protection as compose sees it: what it answers for the recipients, held back or
/// out of date, and what is asked of it.
@MainActor private final class FakeProtectionUI: ProtectionUI {
    let protection: String
    var rank: Int?
    init(id: String = "fake", rank: Int? = nil) {
        protection = id
        self.rank = rank
    }
    private(set) var rankAsked = 0
    /// The accounts compose asked about, in order.
    private(set) var accountsAsked: [String] = []
    func composeRank(for account: EngineAccount) -> Int? {
        rankAsked += 1
        accountsAsked.append(account.id)
        return rank
    }
    var answer = ComposeProtection(lockOn: true, mustAsk: true, recipients: [:])
    private(set) var asked: [[String]] = []
    /// The owner's lock each question carried, in order.
    private(set) var locksAsked: [Bool?] = []
    /// When set, the answer follows the recipients: these have keys, the rest do not.
    var haveKeys: Set<String>?
    /// While set, an answer waits until `open()`.
    var isGated = false
    /// Run as each question is asked (with how many have been), before it is answered.
    var onAsk: ((Int) -> Void)?
    private var waiters: [CheckedContinuation<Void, Never>] = []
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
        locksAsked.append(ownerLock)
        accountsAsked.append(account.id)
        onAsk?(asked.count)
        var result = answer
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

/// What the lock does to a message at Send, Keep and reopening: encrypted, signed, plain, asked
/// about, or left to the engine.
@MainActor @Suite struct ComposeProtectionScenarioTests {
    private typealias MailAddress = OutwrightClient.MailAddress
    private let keys = ["bo@example.org": RecipientKey.has, "cy@example.org": .changed]

    private func address(_ email: String) -> MailAddress { MailAddress(name: nil, email: email) }

    @Test(.scenario) func theLockAtSendKeepAndReopen() async throws {
        let rig = try await ComposeRig.make()

        @MainActor func make(
            _ ui: (any ProtectionUI)?, protection: ComposeProtection?, to: [String] = ["bo@example.org", "Cy@example.org"],
            accounts: [ComposeAccount] = [ComposeRig.anna], screens: [any ProtectionUI] = []
        ) async throws -> ComposeModel {
            let model = try await rig.model(accounts: accounts, protectionUI: ui, protectionScreens: screens)
            model.to = to.map { MailAddress(name: nil, email: $0) }
            model.protection = protection
            return model
        }
        @MainActor func state(
            lockOn: Bool = true, mustAsk: Bool = true, _ recipients: [String: RecipientKey]? = nil, canProtect: Bool = true,
            canEncrypt: Bool = true, signOn: Bool = false, separately: Bool = false, needsKey: Bool = false
        ) -> ComposeProtection {
            var made = ComposeProtection(
                lockOn: lockOn, mustAsk: mustAsk, recipients: recipients ?? keys, canProtect: canProtect,
                canEncrypt: canEncrypt, signOn: signOn, signsSeparately: separately)
            made.signatureNeedsKey = needsKey
            return made
        }
        /// The last write asked the message to go with `protect`, with the owner's yes when `chosen` says so.
        func sentIs(
            _ protect: String?, chosen: Bool? = nil, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
        ) async throws {
            let last = try #require(await rig.lastProtect(), sourceLocation: sourceLocation)
            #expect(last.protect == protect, comment, sourceLocation: sourceLocation)
            if let chosen { #expect(last.chosen == chosen, comment, sourceLocation: sourceLocation) }
        }
        var noKey = keys
        noKey["cy@example.org"] = RecipientKey.none

        try await step("a lock on sends it encrypted, without the owner's word") {
            let model = try await make(FakeProtectionUI(), protection: state())
            try await model.send()
            try await sentIs("both", chosen: false)
        }
        try await step("someone without a key stops Send, plain goes plain with the owner's yes, removing them encrypts") {
            let before = await rig.writes().count
            let model = try await make(FakeProtectionUI(), protection: state(noKey))
            await #expect(throws: ComposeError.needsProtectionChoice(missing: [address("Cy@example.org")])) {
                try await model.send()
            }
            #expect(!model.isFinished && model.draftID == nil)
            #expect(await rig.writes().count == before)
            try await model.send(choice: .sendPlain)
            try await sentIs("none", chosen: true)
            let removing = try await make(FakeProtectionUI(), protection: state(noKey))
            try await removing.send(choice: .removeKeyless)
            #expect(removing.to.map(\.email) == ["bo@example.org"])
            #expect(await rig.writes().last?["to"] == "bo@example.org")
            try await sentIs("both", chosen: false)
            let alone = try await make(
                FakeProtectionUI(), protection: state(["bo@example.org": .none]), to: ["bo@example.org"])
            let count = await rig.writes().count
            await #expect(throws: ComposeError.noRecipients) { try await alone.send(choice: .removeKeyless) }
            #expect(alone.to.map(\.email) == ["bo@example.org"])
            #expect(await rig.writes().count == count)
        }
        try await step("a lock off sends plain, and one the owner turned off carries the owner's yes") {
            let off = try await make(FakeProtectionUI(), protection: state(lockOn: false, mustAsk: false, [:]))
            try await off.send()
            try await sentIs("none")
            await rig.writing.setAsksUnencrypted(true)
            let turned = try await make(FakeProtectionUI(), protection: state())
            turned.toggleLock()
            try await turned.send()
            try await sentIs("none", chosen: true)
            #expect(turned.isFinished)
            await rig.writing.setAsksUnencrypted(false)
        }
        try await step("signing: signed without the lock, plain chosen still signed, a wish with someone keyless signs, no account no signature") {
            let signed = try await make(FakeProtectionUI(), protection: state(lockOn: false, mustAsk: false, [:], signOn: true))
            try await signed.send()
            try await sentIs("sign")
            let plain = try await make(FakeProtectionUI(), protection: state(noKey, signOn: true))
            try await plain.send(choice: .sendPlain)
            try await sentIs("sign", chosen: true)
            let wish = try await make(FakeProtectionUI(), protection: state(mustAsk: false, noKey, signOn: true))
            try await wish.send()
            try await sentIs("sign")
            let cannot = try await make(
                FakeProtectionUI(), protection: state(lockOn: false, mustAsk: false, [:], canProtect: false, signOn: true))
            try await cannot.send()
            try await sentIs("none", "an account that can't protect can't sign either")
            let both = try await make(FakeProtectionUI(), protection: state(mustAsk: false, signOn: true))
            try await both.send()
            try await sentIs("both", "encrypted, the signature is inside")
        }
        try await step("signing is the owner's choice, and turning it off is a change that ✕ asks about") {
            let model = try await make(
                FakeProtectionUI(), protection: state(lockOn: false, mustAsk: false, [:], signOn: true))
            model.toggleSign()
            #expect(model.protection?.signOn == false)
            try await model.send()
            try await sentIs("none")
            let changed = try await make(
                FakeProtectionUI(), protection: state(lockOn: false, mustAsk: false, [:], signOn: true), to: [])
            #expect(!changed.hasChanges)
            changed.toggleSign()
            #expect(changed.hasChanges && changed.closeChoice == .ask)
        }
        try await step("a calendar reply is never protected, and without the build's protection the engine decides") {
            await rig.writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "subject": .string("Accepted"),
                "calendar": .bool(true), "protect": .string("both")
            ])
            let reply = try await rig.model(.draft("m4"), protectionUI: FakeProtectionUI())
            reply.protection = state(["bo@example.org": RecipientKey.none])
            try await reply.send()
            try await sentIs("none")
            let engines = try await make(nil, protection: nil)
            engines.protection = state(["bo@example.org": RecipientKey.none])
            try await engines.send()
            try await sentIs(nil, chosen: false)
        }
        try await step("the lock flips as the owner's choice, and turning it on asks the protection again with the lock") {
            let ui = FakeProtectionUI()
            let model = try await make(ui, protection: state(lockOn: false, mustAsk: false, [:]))
            let before = ui.asked.count
            await model.toggleLock()?.value
            #expect(model.protection?.lockOn == true && model.protection?.mustAsk == true)
            #expect(ui.asked.count == before + 1 && ui.locksAsked.last == true)
            await model.toggleLock()?.value
            #expect(model.protection?.lockOn == false && ui.asked.count == before + 1)
            let refreshing = FakeProtectionUI()
            refreshing.answer = state(mustAsk: false)
            let asked = try await make(refreshing, protection: nil)
            await asked.refreshProtection()
            #expect(refreshing.asked == [["bo@example.org", "Cy@example.org"]] && asked.protection == refreshing.answer)
        }
        try await step("a draft kept locked is kept encrypted, and kept while the answer is unknown leaves what was kept") {
            let locked = try await make(FakeProtectionUI(), protection: state())
            locked.toggleLock()
            locked.toggleLock()
            try await locked.close()
            try await sentIs("both", chosen: false)
            let model = try await make(FakeProtectionUI(), protection: state())
            try await model.keep()
            try await sentIs("both")
            model.protection = nil
            model.subject = "changed"
            let before = await rig.writes().count
            try await model.keep()
            let writes = await rig.writes()
            #expect(writes.count == before + 1 && writes.last?["kind"] == "draft" && writes.last?["protect"] == nil)
        }
        try await step("a reopened draft asks about those without keys, a signed one is not locked, signed to someone keyless stays signed") {
            let ui = FakeProtectionUI()
            ui.haveKeys = ["bo@example.org"]
            ui.answer.mustAsk = false
            await rig.writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org", "Cy@example.org"), "protect": .string("both")
            ])
            let locked = try await rig.model(.draft("m5"), protectionUI: ui)
            await locked.refreshProtection()
            await #expect(throws: ComposeError.needsProtectionChoice(missing: [address("Cy@example.org")])) {
                try await locked.send()
            }
            let signing = FakeProtectionUI()
            signing.haveKeys = ["bo@example.org"]
            signing.answer = state(lockOn: false, mustAsk: false, [:], signOn: true)
            await rig.writing.start("draft", ["account": .string("a1"), "to": addressesJSON("bo@example.org"), "protect": .string("sign")])
            let signed = try await rig.model(.draft("m5"), protectionUI: signing)
            #expect(signed.ownerLock == nil)
            await signed.refreshProtection()
            try await signed.send()
            try await sentIs("sign")
            let keyless = FakeProtectionUI()
            keyless.haveKeys = []
            keyless.answer = state(lockOn: false, mustAsk: false, [:])
            keyless.answer.signatureNeedsKey = true
            await rig.writing.start("draft", ["account": .string("a1"), "to": addressesJSON("cy@example.org"), "protect": .string("sign")])
            let toKeyless = try await rig.model(.draft("m5"), protectionUI: keyless)
            await toKeyless.refreshProtection()
            #expect(toKeyless.protectionNote() == .signedToKeyless)
            try await toKeyless.send()
            try await sentIs("sign")
        }
        try await step("a send the protection never answers for the recipients asks the owner, and plain still signs on the owner's word") {
            let ui = FakeProtectionUI()
            let model = try await make(ui, protection: state(lockOn: false, mustAsk: false, signOn: true))
            ui.onAsk = { count in model.cc.append(MailAddress(name: nil, email: "c\(count)@example.org")) }
            try await model.send(afterLookupOf: [:], choice: .sendPlain)
            try await sentIs("sign")
            for ownerSigns in [false, true] {
                let other = FakeProtectionUI()
                let earlier = state(lockOn: false, mustAsk: false, signOn: !ownerSigns, needsKey: true)
                let again = try await make(other, protection: earlier)
                if ownerSigns { again.toggleSign() }
                other.onAsk = { count in again.cc.append(MailAddress(name: nil, email: "c\(count)@example.org")) }
                try await again.send(afterLookupOf: [:], choice: .sendPlain)
                try await sentIs(ownerSigns ? "sign" : "none")
            }
            let needing = try await make(FakeProtectionUI(), protection: state(signOn: true, needsKey: true))
            #expect(needing.plainSignedNeedsKeys)
            needing.toggleSign()
            #expect(!needing.plainSignedNeedsKeys)
            let everyoneReads = try await make(FakeProtectionUI(), protection: state(signOn: true))
            #expect(!everyoneReads.plainSignedNeedsKeys)
            let churning = FakeProtectionUI()
            churning.answer = state(lockOn: false, mustAsk: false, [:])
            let asked = try await make(churning, protection: state(lockOn: false, mustAsk: false, [:]))
            churning.onAsk = { count in asked.cc.append(MailAddress(name: nil, email: "p\(count)@example.org")) }
            await #expect(throws: ComposeError.self) { try await asked.send(afterLookupOf: [:]) }
            #expect(churning.asked.count == 3 && !asked.isFinished && asked.protection?.mustAsk == true)
        }
        try await step("an answer that comes late, or for other recipients, or for another address, is dropped") {
            let ui = FakeProtectionUI()
            ui.isGated = true
            defer { ui.open() }
            ui.answer = state(lockOn: false, mustAsk: false, [:])
            let model = try await make(ui, protection: state(lockOn: false, mustAsk: false, [:]))
            let late = Task { await model.refreshProtection() }
            try await waitUntil("the question asked") { !ui.asked.isEmpty }
            model.toggleLock()
            ui.open()
            _ = try await finished(late)
            #expect(model.protection?.lockOn == true)

            let racing = FakeProtectionUI()
            racing.isGated = true
            defer { racing.open() }
            let both = try await make(racing, protection: nil, to: ["bo@example.org"])
            racing.answer = state(["bo@example.org": RecipientKey.none])
            let older = Task { await both.refreshProtection() }
            try await waitUntil("the first question held") { racing.held == 1 }
            racing.answer = state(["bo@example.org": .has])
            let newer = Task { await both.refreshProtection() }
            try await waitUntil("the second question held") { racing.held == 2 }
            racing.openNewest()
            _ = try await finished(newer)
            racing.open()
            _ = try await finished(older)
            #expect(both.protection?.recipients["bo@example.org"] == .has, "the newer answer is kept")

            let annaInfo = ComposeAccount(
                id: "a1", name: "Anna", email: "anna@example.org", senders: [EngineSender(address: "info@example.org")])
            let one = FakeProtectionUI(id: "one", rank: 1)
            let chosen = try await rig.model(accounts: [annaInfo], accountInView: "a1", protectionScreens: [one])
            chosen.to = [address("bo@example.org")]
            one.isGated = true
            defer { one.open() }
            let asking = Task { await chosen.refreshProtection() }
            try await waitUntil("asked") { !one.asked.isEmpty }
            chosen.choose(ComposeSender(account: "a1", address: "info@example.org"))
            one.open()
            #expect(try await finished(asking).get() == false)
        }
        try await step("a send asks again when the recipients changed meanwhile, and never goes by the answer for others") {
            let ui = FakeProtectionUI()
            ui.answer = state(lockOn: false, mustAsk: false, [:])
            let model = try await make(ui, protection: state(mustAsk: true, [:]))
            ui.onAsk = { count in if count == 1 { model.cc.append(MailAddress(name: nil, email: "dee@example.org")) } }
            try await model.send(afterLookupOf: [:])
            #expect(ui.asked.count == 2 && model.isFinished)
            try await sentIs("none")
        }
        try await step("each screen compose opens tells the message, which asks again and shows the answer") {
            for screen in ["setup", "personKey", "keyImporter"] {
                let ui = FakeProtectionUI()
                ui.haveKeys = []
                let model = try await make(ui, protection: nil, to: ["bo@example.org"])
                await model.refreshProtection()
                #expect(model.protection?.recipients["bo@example.org"] == RecipientKey.none)
                switch screen {
                case "setup": _ = model.accountSetup
                case "personKey": _ = model.personKeySection(for: "bo@example.org")
                default: _ = model.keyImporter(for: "bo@example.org")
                }
                let changed = try #require(ui.told.last, "\(screen)")
                ui.haveKeys = ["bo@example.org"]
                await changed()
                #expect(model.protection?.recipients["bo@example.org"] == .has, "\(screen)")
            }
        }
        try await step("recipients typed are looked up before sending, with the last typing, and added once if the send fails") {
            let ui = FakeProtectionUI()
            ui.haveKeys = ["bo@example.org", "dee@example.org"]
            let model = try await make(ui, protection: state([:]), to: ["bo@example.org"])
            try await model.send(afterLookupOf: [.to: "dee@example.org"], choice: .removeKeyless)
            #expect(await rig.writes().last?["to"] == "bo@example.org, dee@example.org")
            try await sentIs("both")
            #expect(model.to.map(\.email) == ["bo@example.org", "dee@example.org"])

            let typing = FakeProtectionUI()
            typing.haveKeys = ["bo@example.org"]
            let typist = try await make(typing, protection: state(lockOn: false, mustAsk: false, [:]), to: ["bo@example.org"])
            let editor = FakeComposeEditor()
            typist.editor = editor
            typist.typed("<div>Hej</div>")
            editor.content = EditorChange(html: "<div>Hej Bo</div>", hasContent: true)
            try await typist.send(afterLookupOf: [:])
            #expect(await rig.writes().last?["html"] == "<div>Hej Bo</div>")

            let failing = FakeProtectionUI()
            failing.haveKeys = ["bo@example.org", "dee@example.org"]
            let retried = try await make(failing, protection: state([:]), to: ["bo@example.org"])
            await rig.writing.failWrites(["server_failed"])
            await #expect(throws: ComposeError.store) { try await retried.send(afterLookupOf: [.to: "dee@example.org"]) }
            #expect(retried.to.map(\.email) == ["bo@example.org"])
            try await retried.send(afterLookupOf: [.to: "dee@example.org"])
            #expect(retried.to.map(\.email) == ["bo@example.org", "dee@example.org"])
        }
        try await step("overlapping sends run once") {
            let ui = FakeProtectionUI()
            ui.isGated = true
            defer { ui.open() }
            ui.haveKeys = ["bo@example.org", "cy@example.org"]
            let model = try await make(ui, protection: state([:]))
            let before = await rig.writes().count
            let first = Task { try await model.send(afterLookupOf: [:]) }
            try await waitUntil("the first send begun") { model.isSending }
            let second = try await ended("the second send refused") { try await model.send(afterLookupOf: [:]) }
            #expect(throws: ComposeError.alreadySending) { try second.get() }
            ui.open()
            try await first.value
            #expect(ui.asked.count == 1 && !model.isSending && model.isFinished)
            #expect(await rig.writes().count == before + 1)
        }
        try await step("a reply to protected mail is kept protected even before the protection has answered") {
            await rig.writing.start("reply", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "original": .string("decrypted")
            ])
            let model = try await rig.model(.reply("m7"), protectionUI: FakeProtectionUI())
            #expect(model.protection == nil)
            model.typed("<div>Agreed.</div>")
            try await model.keep()
            try await sentIs("both", chosen: false)
            await rig.writing.start("reply", ["account": .string("a1"), "original": .string("failed")])
            let failed = try await rig.model(.reply("m7"), protectionUI: FakeProtectionUI())
            failed.typed("<div>Agreed.</div>")
            try await failed.keep()
            try await sentIs("both")
            #expect(failed.original == .failed)
            await rig.writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "original": .string("decrypted"),
                "protect": .string("none")
            ])
            let draft = try await rig.model(.draft("m3"), protectionUI: FakeProtectionUI())
            #expect(draft.ownerLock == true)
            draft.subject = "Changed"
            try await draft.keep()
            try await sentIs("both", "a draft the server held encrypted is locked again")
        }
        try await step("a protection that cannot protect from the account stops Send where it must ask, and offers plain") {
            let model = try await make(FakeProtectionUI(), protection: state(lockOn: false, canProtect: false))
            await #expect(throws: ComposeError.protectionUnavailable) { try await model.send() }
            #expect(!model.isFinished)
            try await model.send(choice: .sendPlain)
            try await sentIs("none", chosen: true)
            let quiet = try await make(FakeProtectionUI(), protection: state(lockOn: false, mustAsk: false, canProtect: false))
            try await quiet.send()
            try await sentIs("none")
            let signsOnly = try await make(
                FakeProtectionUI(), protection: state(lockOn: false, mustAsk: false, canEncrypt: false, signOn: true, separately: true))
            signsOnly.toggleLock()
            #expect(signsOnly.protection?.lockOn == false)
            try await signsOnly.send()
            try await sentIs("sign")
            let asking = try await make(
                FakeProtectionUI(), protection: state(lockOn: false, canEncrypt: false, signOn: true, separately: true))
            await #expect(throws: ComposeError.protectionUnavailable) { try await asking.send() }
            try await asking.send(choice: .sendPlain)
            try await sentIs("sign", chosen: true)
        }
        try await step("a kept draft reopens as it was kept: the kind is read as it opens") {
            @MainActor func kept(_ protect: String, canProtect: Bool) async throws -> ComposeModel {
                await rig.writing.start("draft", [
                    "account": .string("a1"), "to": addressesJSON("bo@example.org"), "subject": .string("S"),
                    "text": .string("Hi"), "protect": .string(protect)
                ])
                let ui = FakeProtectionUI()
                ui.answer = ComposeProtection(
                    lockOn: false, mustAsk: false, recipients: ["bo@example.org": .has], canProtect: canProtect,
                    signOn: false, signsSeparately: true)
                let model = try await rig.model(.draft("m8"), protectionUI: ui)
                await model.refreshProtection()
                return model
            }
            let encrypt = try await kept("encrypt", canProtect: true)
            #expect(encrypt.protection?.signOn == false)
            encrypt.toggleSign()
            encrypt.subject = "Changed"
            try await encrypt.keep()
            try await sentIs("both")
            encrypt.ownerSign = nil
            await encrypt.refreshProtection()
            #expect(encrypt.protection?.signOn == false, "what this model keeps it with since does not change how it reopened")
            try await (try await kept("both", canProtect: true)).send()
            try await sentIs("both")
            try await (try await kept("encrypt", canProtect: true)).send()
            try await sentIs("encrypt")
            let cannot = try await kept("encrypt", canProtect: false)
            cannot.draftWasProtected = true
            cannot.subject = "Changed"
            try await cannot.keep()
            try await sentIs("encrypt")
        }
        try await step("which protection compose uses: the highest ranked, the first when none is set up, chosen once per account and address") {
            let ranked = try await make(nil, protection: nil, screens: [FakeProtectionUI(id: "one", rank: 1), FakeProtectionUI(id: "two", rank: 2)])
            #expect(ranked.protectionUI?.protection == "two")
            let unset = try await make(nil, protection: nil, screens: [FakeProtectionUI(id: "one"), FakeProtectionUI(id: "two")])
            #expect(unset.protectionUI?.protection == "one")
            let one = FakeProtectionUI(id: "one", rank: 1)
            let twice = try await rig.model(accounts: [ComposeRig.anna, ComposeRig.bo], protectionScreens: [one])
            for _ in 0..<5 { _ = twice.protectionUI }
            #expect(one.rankAsked == 1)
            twice.from = "a2"
            for _ in 0..<5 { _ = twice.protectionUI }
            #expect(one.rankAsked == 2)
            let annaInfo = ComposeAccount(
                id: "a1", name: "Anna", email: "anna@example.org", senders: [EngineSender(address: "Info@example.org")])
            let asked = FakeProtectionUI(id: "one", rank: 1)
            let own = try await rig.model(accounts: [annaInfo], accountInView: "a1", protectionScreens: [asked])
            own.to = [address("bo@example.org")]
            await own.refreshProtection()
            #expect(asked.accountsAsked.last == "a1")
            own.choose(ComposeSender(account: "a1", address: "Info@example.org"))
            await own.signatureSwap?.value
            await own.refreshProtection()
            #expect(own.modelAccount?.id == "a1/info@example.org" && own.modelAccount?.address == "Info@example.org")
            #expect(asked.accountsAsked.suffix(2) == ["a1/info@example.org", "a1/info@example.org"])
        }
        try await step("a lock without signing is encrypt when the protection signs separately, both when signing is part of the lock") {
            @MainActor func locked(signsSeparately: Bool, signOn: Bool) async throws -> ComposeModel {
                let model = try await make(nil, protection: nil, screens: [FakeProtectionUI()])
                model.to = [address("bo@example.org")]
                model.protection = state(["bo@example.org": .has], signOn: signOn, separately: signsSeparately)
                return model
            }
            for (separately, signOn, expected) in [(true, false, "encrypt"), (true, true, "both"), (false, false, "both")] {
                let model = try await locked(signsSeparately: separately, signOn: signOn)
                try await model.send()
                try await sentIs(expected, "separately \(separately), signed \(signOn)")
            }
        }
        try await step("the line under the subject says what Send will do") {
            let anna = address("Anna@example.org")
            let bo = address("bo@example.org")
            @MainActor func note(
                _ made: ComposeProtection?, _ recipients: [MailAddress], fromStart: Bool = false, ownerLock: Bool? = nil
            ) -> ProtectionNote? {
                ComposeModel.note(made, recipients: recipients, protectedFromStart: fromStart, ownerLock: ownerLock)
            }
            let known = ["anna@example.org": RecipientKey.has, "bo@example.org": .has]
            #expect(note(state(mustAsk: false, known), [anna, bo]) == .encrypted)
            #expect(note(state(mustAsk: false, ["anna@example.org": .has, "bo@example.org": .changed]), [anna, bo]) == .keyChanged)
            let keyless = ["anna@example.org": RecipientKey.has, "bo@example.org": .none]
            #expect(note(state(keyless), [anna, bo]) == .notEveryone)
            #expect(note(state(mustAsk: false, keyless), [anna, bo]) == nil, "only a wish: Send sends it as it is")
            #expect(note(state(mustAsk: false, ["anna@example.org": .looking]), [anna]) == .checking)
            #expect(note(state(mustAsk: false, ["anna@example.org": .has]), [anna, bo]) == .checking)
            #expect(note(state(lockOn: false, mustAsk: false, [:], signOn: true), [anna]) == nil)
            #expect(note(state(lockOn: false, mustAsk: true, [:], canProtect: false), [anna]) == .cannotProtect)
            #expect(note(state(mustAsk: true, [:], canProtect: false), [anna]) == .cannotProtect)
            #expect(note(state(lockOn: false, mustAsk: false, [:], canProtect: false), [anna], fromStart: true) == .cannotProtect)
            #expect(note(state(lockOn: false, mustAsk: true, [:], canProtect: false), [anna], ownerLock: false) == nil)
            #expect(note(state(lockOn: false, mustAsk: false, [:], canProtect: false), [anna]) == nil)
            let signed = state(lockOn: false, mustAsk: false, keyless, signOn: true, needsKey: true)
            #expect(note(signed, [anna, bo]) == .signedToKeyless && note(signed, [anna]) == nil)
            var unsigned = signed
            unsigned.signOn = false
            #expect(note(unsigned, [anna, bo]) == nil)
            var everyoneReads = signed
            everyoneReads.signatureNeedsKey = false
            #expect(note(everyoneReads, [anna, bo]) == nil)
            var asking = signed
            asking.lockOn = true
            asking.mustAsk = true
            #expect(note(asking, [anna, bo]) == .notEveryone)
            #expect(note(nil, [anna]) == nil)
        }
    }
}
