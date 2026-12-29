// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightClient
@testable import OutwrightUI

/// What the owner decides about who may reach them and what may act for them: the senders blocked
/// per account, the automatic replies, what agents may do, and the questions the daemon asks the
/// owner to confirm.
@MainActor @Suite struct SenderControlsScenarioTests {
    @Test(.scenario) func blockedSendersAreListedPerAccountAndUnblocked() async throws {
        var (anna, home) = ("", "")
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            home = await mail.addAccount("home@example.org")
            await mail.block("spam@example.org", on: home)
            await mail.block("news@example.org", on: anna)
            await mail.block("ads@example.org", on: anna)
        }
        defer { world.close() }
        let model = BlockedSendersModel(app: world.app)

        try await step("each account with blocked senders is a section, in the accounts' order, titled by its address") {
            await model.load()
            #expect(model.sections.map(\.account) == [anna, home])
            #expect(model.sections.map(\.title) == ["anna@example.org", "home@example.org"])
            #expect(model.sections.first?.senders.map(\.address) == ["ads@example.org", "news@example.org"])
            #expect(model.sections.last?.senders.map(\.address) == ["spam@example.org"] && model.failure == nil)
        }
        try await step("an account turned off on this device keeps its section and its title") {
            try await world.app.settings.setAccountOff(anna, off: true)
            await model.load()
            #expect(model.sections.map(\.account) == [anna, home])
            #expect(model.sections.map(\.title) == ["anna@example.org", "home@example.org"])
            try await world.app.settings.setAccountOff(anna, off: false)
        }
        try await step("the blocked broadcast, another device's block brought in from the server, reads the list again") {
            await world.mail.block("more@example.org", on: anna)
            await world.engine.broadcast("blocked_senders", .object(["account": .string(anna)]))
            try await waitUntil("the sender listed") { model.senders.contains { $0.address == "more@example.org" } }
            #expect(model.sections.first?.senders.map(\.address) == ["ads@example.org", "more@example.org", "news@example.org"])
        }
        try await step("a failed unblock puts the row back and says so") {
            let sender = try #require(model.sections.first?.senders.last)
            await world.mail.fail("mail.unblock")
            await model.unblock(sender)
            #expect(model.sections.first?.account == anna)
            #expect(model.sections.first?.senders.map(\.address) == ["ads@example.org", "more@example.org", "news@example.org"])
            #expect(model.failure == .unblock)
            await world.mail.succeed("mail.unblock")
        }
        try await step("Unblock takes the row away before the engine answers and tells it the account and the address") {
            let sender = try #require(model.sections.last?.senders.first)
            await world.mail.hold("mail.unblock")
            let unblocking = Task { await model.unblock(sender) }
            try await world.mail.whenHeld("mail.unblock")
            #expect(model.sections.map(\.account) == [anna])
            await world.mail.release("mail.unblock")
            _ = try await finished(unblocking, "the unblock")
            #expect(await world.commands("mail.unblock").last?.params == ["account": home, "address": "spam@example.org"])
            #expect(await world.mail.blocked.map(\.address).contains("spam@example.org") == false)
        }
    }

    private static let sieve: [String: JSONValue] = [
        "path": .string("manageSieve"), "canSchedule": .bool(true), "message": .string("Away")
    ]

    @Test(.scenario) func automaticRepliesAreSetShownAtOnceAndTurnedOff() async throws {
        let world = try await MailWorld.make()
        defer { world.close() }
        /// A model for a new account whose reply state is `state`, read once.
        func page(_ state: [String: JSONValue]) async throws -> (id: String, model: AutoRepliesModel) {
            let id = await world.mail.addAccount("a\(UUID().uuidString.prefix(8).lowercased())@example.org")
            await world.mail.changeAccounts { $0.autoReplies[id] = state }
            let model = AutoRepliesModel(app: world.app, account: id)
            await model.load()
            return (id, model)
        }

        try await step("the row is hidden where there is no way to set replies") {
            #expect(!AutoRepliesModel.showsRow(nil))
            #expect(!AutoRepliesModel.showsRow(AutoReplies(account: "a", path: "none")))
            #expect(!AutoRepliesModel.showsRow(AutoReplies(account: "a", path: "")))
            #expect(AutoRepliesModel.showsRow(AutoReplies(account: "a", path: "manageSieve")))
        }
        try await step("turning on shows at once and waits for the message, nothing reaching the server before it") {
            let (id, model) = try await page(Self.sieve)
            await model.setEnabled(true)
            let early = await world.commands("accounts.autoreplies.set").isEmpty
            #expect(model.state?.enabled == true && early)
            await model.setMessage("Back Monday")
            #expect(await world.commands("accounts.autoreplies.set").last?.params
                == ["account": id, "enabled": "yes", "message": "Back Monday"])
        }
        try await step("the message held is sent on leaving it as it was, and with none the switch goes back off") {
            let (id, model) = try await page(Self.sieve)
            await model.setEnabled(true)
            await model.leave(message: "Away")
            #expect(await world.commands("accounts.autoreplies.set").last?.params == ["account": id, "enabled": "yes", "message": "Away"])
            var bare = Self.sieve
            bare["message"] = .string("")
            let (_, empty) = try await page(bare)
            let sent = await world.commands("accounts.autoreplies.set").count
            await empty.setEnabled(true)
            await empty.leave(message: "")
            let after = await world.commands("accounts.autoreplies.set").count
            #expect(empty.state?.enabled == false && after == sent)
        }
        try await step("a change shows before the engine answers, and the later of two changes wins") {
            var on = Self.sieve
            on["enabled"] = .bool(true)
            let (_, model) = try await page(on)
            await world.mail.hold("accounts.autoreplies.set")
            let changing = Task { await model.setMessage("Back Monday") }
            try await world.mail.whenHeld("accounts.autoreplies.set")
            #expect(model.state?.message == "Back Monday")
            await model.setMessage("Two")
            await world.mail.release("accounts.autoreplies.set")
            _ = try await finished(changing, "the earlier change")
            let failed = model.failed
            #expect(model.state?.message == "Two" && !failed)
        }
        try await step("the row comes once the server is looked at, without leaving the page") {
            var started = Self.sieve
            started["path"] = .string("")
            let undecided = started
            let id = await world.mail.addAccount("late@example.org")
            await world.mail.changeAccounts { $0.autoReplies[id] = undecided }
            let sleeps = ManualSleeps()
            let reading = Task {
                await AutoRepliesModel.readDecided(
                    app: world.app, account: id, pauses: [.seconds(1), .seconds(2), .seconds(4)], sleep: sleeps.sleep)
            }
            defer {
                reading.cancel()
                sleeps.cancelAll()
            }
            try await waitUntil("the first pause") { sleeps.count(.seconds(1)) == 1 }
            await world.mail.changeAccounts { $0.autoReplies[id]?["path"] = .string("manageSieve") }
            sleeps.end(.seconds(1))
            #expect(try await finished(reading, "the row read").get()?.path == "manageSieve")
        }
        try await step("the period and the audience are shown only where the account allows them") {
            var noPeriod = Self.sieve
            noPeriod["canSchedule"] = .bool(false)
            noPeriod["enabled"] = .bool(true)
            #expect(try await !page(noPeriod).model.showsPeriod)
            var on = Self.sieve
            on["enabled"] = .bool(true)
            let (id, with) = try await page(on)
            #expect(with.showsPeriod)
            await with.setPeriod(true, now: Date(timeIntervalSince1970: 1_797_755_000))
            let sent = await world.commands("accounts.autoreplies.set").last?.params
            #expect(sent?["account"] == id && sent?["start"] == "2026-12-20T09:00:00Z" && sent?["end"] == "2026-12-21T09:00:00Z")
            var work = on
            work["path"] = .string("graph")
            work["canAudience"] = .bool(true)
            let (_, audience) = try await page(work)
            #expect(audience.showsAudience && audience.showsOutsideMessage)
            await audience.setOnlyInside(true)
            #expect(!audience.showsOutsideMessage)
            #expect(await world.commands("accounts.autoreplies.set").last?.params["audience"] == "organization")
            work["canAudience"] = .bool(false)
            #expect(try await !page(work).model.showsAudience)
        }
        try await step("a reply set in another app is shown and never changed, and one needing sign-in is not editable") {
            var elsewhere = Self.sieve
            elsewhere["setElsewhere"] = .bool(true)
            let (_, other) = try await page(elsewhere)
            let sent = await world.commands("accounts.autoreplies.set").count
            #expect(!other.isEditable)
            await other.setEnabled(true)
            #expect(await world.commands("accounts.autoreplies.set").count == sent)
            var signIn = Self.sieve
            signIn["path"] = .string("graph")
            signIn["needsSignIn"] = .bool(true)
            let (_, needs) = try await page(signIn)
            #expect(needs.state?.needsSignIn == true && !needs.isEditable)
        }
        try await step("a refused change puts the state back and says so") {
            let (_, model) = try await page(Self.sieve)
            await world.mail.fail("accounts.autoreplies.set")
            await model.setEnabled(true)
            await model.setMessage("Back Monday")
            #expect(model.state?.enabled == false && model.failed)
            await world.mail.succeed("accounts.autoreplies.set")
        }
        try await step("the banner's Turn off turns Outwright's replies off keeping the message, and one for another app has none") {
            var on = Self.sieve
            on["enabled"] = .bool(true)
            let (id, _) = try await page(on)
            await world.mail.changeAccounts { $0.extraAttention[id] = [.object(["id": .string("autoreplies.on")])] }
            await world.app.reloadEngineAccounts()
            await world.app.updateAttention()
            let item = try #require(world.app.attention(for: id).first { $0.id == "autoreplies.on" })
            #expect(AppModel.turnsOff(item))
            await world.app.turnOffAutoReplies(account: id)
            #expect(await world.commands("accounts.autoreplies.set").last?.params == ["account": id, "enabled": "no", "message": "Away"])
            #expect(!world.app.attention(for: id).contains { $0.id == "autoreplies.on" })
            let (other, _) = try await page(Self.sieve)
            await world.mail.changeAccounts { $0.extraAttention[other] = [.object(["id": .string("autoreplies.elsewhere")])] }
            await world.app.reloadEngineAccounts()
            await world.app.updateAttention()
            let elsewhere = try #require(world.app.attention(for: other).first { $0.id == "autoreplies.elsewhere" })
            #expect(!AppModel.turnsOff(elsewhere))
        }
    }

    @Test(.scenario) func whatAgentsMayDoIsSetAndTheirLeaveEnded() async throws {
        var made = ""
        let world = try await MailWorld.make { mail in made = await mail.addAccount("anna@example.org") }
        defer { world.close() }
        let anna = made

        try await step("each account has its send and delete rule, with the choices each has") {
            let rules = try #require(await world.app.agentRules())
            #expect(rules.map(\.kind) == [.send, .delete])
            #expect(rules.allSatisfy { $0.account == anna && $0.value == "ask" && $0.until == nil })
            #expect(rules[0].choices.map(\.value) == ["ask", "always", "drafts", "never"])
            #expect(rules[1].choices.map(\.value) == ["ask", "always", "never"])
        }
        try await step("a chosen rule is set and read back, and one the engine refuses is not saved") {
            let delete = try #require(await world.app.agentRules()?.first { $0.kind == .delete })
            #expect(await world.app.setAgentRule(delete, to: "always"))
            #expect(await world.mail.accountsFake.settings["gate.\(anna).delete"]?.string == "always")
            #expect(await world.app.agentRules()?.first { $0.kind == .delete }?.value == "always")
            await world.mail.changeAccounts { $0.refusedSettings["gate.\(anna).send"] = "declined" }
            let send = try #require(await world.app.agentRules()?.first { $0.kind == .send })
            #expect(await !world.app.setAgentRule(send, to: "never"))
            await world.mail.changeAccounts { $0.refusedSettings = [:] }
        }
        try await step("a running leave shows its end, ending it keeps the rule, and a rule changed elsewhere is kept") {
            await world.mail.changeAccounts { $0.gateUntil["gate.\(anna).send"] = "2026-11-25T14:32:00.123456789Z" }
            let send = try #require(await world.app.agentRules()?.first { $0.kind == .send })
            let until = try #require(send.until)
            #expect(abs(until.timeIntervalSince1970 - 1_795_617_120.123) < 0.01)
            #expect(await world.app.endAgentLeave(send))
            let after = try #require(await world.app.agentRules()?.first { $0.kind == .send })
            #expect(after.until == nil && after.value == "ask")
            await world.mail.changeAccounts { $0.gateUntil["gate.\(anna).send"] = "2026-11-25T14:32:00Z" }
            let shown = try #require(await world.app.agentRules()?.first { $0.kind == .send })
            await world.mail.changeAccounts { $0.settings["gate.\(anna).send"] = .string("never") }
            #expect(await world.app.endAgentLeave(shown))
            #expect(await world.mail.accountsFake.settings["gate.\(anna).send"]?.string == "never")
            await world.mail.changeAccounts { $0.settings["gate.\(anna).send"] = .string("ask") }
        }
        try await step("a leave's end reads with an offset") {
            let utc = EngineSetting.instant("2026-11-25T14:32:00Z")
            #expect(utc != nil && EngineSetting.instant("2026-11-25T15:32:00.5+01:00") == utc?.addingTimeInterval(0.5))
            #expect(EngineSetting.instant("soon") == nil)
        }
        try await step("a choice stays while it is saved, and one not taken goes back to what the daemon has") {
            let saving = TestGate()
            defer { saving.open() }
            let mail = world.mail
            await world.engine.setSettingsScript { request in
                if request["operation"]?.string == "settings.set" { await saving.wait() }
                return await mail.settingsAnswer(request)
            }
            let model = AgentRulesModel(app: world.app)
            await model.reload()
            let send: @MainActor () -> String? = { model.rules.first { $0.kind == .send }?.value }
            let rule = try #require(model.rules.first { $0.kind == .send })
            let change = Task { await model.change(rule, to: "never") }
            try await waitUntil("the choice shown") { send() == "never" }
            saving.open()
            _ = try await finished(change, "the change")
            #expect(send() == "never" && !model.failed)
            #expect(await world.mail.accountsFake.settings["gate.\(anna).send"]?.string == "never")
            await world.mail.changeAccounts { $0.refusedSettings["gate.\(anna).send"] = "declined" }
            let refused = try #require(model.rules.first { $0.kind == .send })
            await model.change(refused, to: "drafts")
            #expect(model.failed && send() == "never", "back to what the daemon has")
        }
    }

    private func ask(
        _ id: String, kind: String? = "confirm", text: String = "Send this message?", report: JSONValue? = nil,
        options: [String]? = nil
    ) throws -> EngineAsk {
        var fields: [String: JSONValue] = ["id": .string(id), "text": .string(text)]
        if let kind { fields["kind"] = .string(kind) }
        if let options { fields["options"] = .array(options.map { .string($0) }) }
        if let report { fields["report"] = report }
        return try JSONDecoder().decode(EngineAsk.self, from: JSONEncoder().encode(JSONValue.object(fields)))
    }

    private func shown(_ confirms: OwnerConfirms, _ id: String) async throws {
        try await waitUntil("\(id) shown") { confirms.current?.id == id }
    }

    @Test(.scenario) func theDaemonsConfirmsAreShownOneAtATimeAndAnswered() async throws {
        let confirms = OwnerConfirms(maxLines: 2, maxLine: 12)

        try await step("a confirm is shown and OK allows it, the choices its ask carries offered, any other a no") {
            let answerAsk = try ask("q1")
            let answer = Task { await confirms.ask(answerAsk) }
            try await shown(confirms, "q1")
            #expect(confirms.current?.text == "Send this message?" && confirms.current?.choices == [.allow, .deny])
            confirms.answer(allow: true)
            #expect(await answer.value == EngineAnswer(text: "ok") && confirms.current == nil)
            let options = ["ok", "ok_for_a_while", "always", "cancel"]
            let wideAsk = try ask("q2", options: options)
            let wide = Task { await confirms.ask(wideAsk) }
            try await shown(confirms, "q2")
            #expect(confirms.current?.choices == [.allow, .allowForAWhile, .alwaysAllow, .deny])
            confirms.answer(.allowForAWhile)
            #expect(await wide.value == EngineAnswer(text: "ok_for_a_while"))
            let plainAsk = try ask("q3")
            let plain = Task { await confirms.ask(plainAsk) }
            try await shown(confirms, "q3")
            confirms.answer(.alwaysAllow)
            #expect(await plain.value == EngineAnswer(text: "cancel"), "a choice the ask did not offer is a no")
        }
        try await step("two confirms queue one at a time, and Cancel or closing the window denies") {
            let firstAsk = try ask("a", text: "First?")
            let first = Task { await confirms.ask(firstAsk) }
            try await shown(confirms, "a")
            let secondAsk = try ask("b", text: "Second?")
            let second = Task { await confirms.ask(secondAsk) }
            try await waitUntil("one waiting") { confirms.waiting >= 1 }
            #expect(confirms.current?.id == "a")
            confirms.answer(allow: false)
            #expect(await first.value == EngineAnswer(text: "cancel"))
            try await shown(confirms, "b")
            confirms.windowClosed("a")
            #expect(confirms.current?.id == "b", "a window closing over a confirm already answered answers nothing")
            confirms.windowClosed("b")
            #expect(await second.value == EngineAnswer(text: "cancel"))
        }
        try await step("a confirm the daemon withdraws is taken down, shown or waiting, and the next is shown") {
            let firstAsk = try ask("c")
            let first = Task { await confirms.ask(firstAsk) }
            try await shown(confirms, "c")
            let secondAsk = try ask("d")
            let second = Task { await confirms.ask(secondAsk) }
            try await waitUntil("one waiting") { confirms.waiting >= 1 }
            first.cancel()
            try await shown(confirms, "d")
            #expect(confirms.waiting == 0)
            #expect(try await finished(first, "the withdrawn ask").get() == EngineAnswer(text: "cancel"))
            let thirdAsk = try ask("e")
            let third = Task { await confirms.ask(thirdAsk) }
            try await waitUntil("one waiting") { confirms.waiting >= 1 }
            third.cancel()
            try await waitUntil("none waiting") { confirms.waiting == 0 }
            #expect(confirms.current?.id == "d")
            confirms.answer(allow: true)
            #expect(await second.value == EngineAnswer(text: "ok"))
            #expect(try await finished(third, "the withdrawn queued ask").get() == EngineAnswer(text: "cancel"))
        }
        try await step("an ordinary or setup question is not a confirm") {
            let setup = try ask("s1", kind: "setup", text: "Which?")
            let plain = try ask("p1", kind: nil, text: "Which?")
            #expect(await confirms.ask(setup) == nil)
            #expect(await confirms.ask(plain) == nil)
            #expect(confirms.current == nil)
        }
        try await step("the report is lines in key order, a line cut and the list capped, with nothing that could forge a line") {
            let report = JSONValue.object([
                "to": .array([.string("bo@example.org"), .string("al@example.org")]),
                "from": .string("me@example.org\nsubject: forged\u{202E}"), "zz": .string("a"), "yy": .string("b")
            ])
            let answerAsk = try ask("r", text: "Send\nthis?", report: report)
            let answer = Task { await confirms.ask(answerAsk) }
            try await shown(confirms, "r")
            let lines = confirms.current?.report ?? []
            #expect(lines.count == 3 && lines.first?.hasPrefix("from: ") == true && lines[0].count <= 12)
            #expect(lines[1].hasPrefix("to: ") && lines.last == "… 2")
            #expect(confirms.current?.text.contains("\n") == false)
            #expect(lines.allSatisfy { !$0.contains("\n") && !$0.unicodeScalars.contains("\u{202E}") })
            confirms.answer(allow: false)
            _ = await answer.value
        }
        try await step("quitting denies every confirm and the ones after") {
            let firstAsk = try ask("q1")
            let first = Task { await confirms.ask(firstAsk) }
            try await shown(confirms, "q1")
            let secondAsk = try ask("q2")
            let second = Task { await confirms.ask(secondAsk) }
            try await waitUntil("one waiting") { confirms.waiting >= 1 }
            confirms.quitting()
            let denied = await first.value
            let deniedToo = await second.value
            #expect(denied == EngineAnswer(text: "cancel") && deniedToo == EngineAnswer(text: "cancel"))
            let late = try ask("q3")
            #expect(await confirms.ask(late) == EngineAnswer(text: "cancel"))
            #expect(confirms.current == nil)
        }
        try await step("the Mac's client answers a confirm the daemon puts outside any job through the window's model") {
            let engine = ScriptedEngine()
            let live = OwnerConfirms()
            let client = AppModel.engineClient(engine, name: "outwright-mac", confirms: live)
            _ = try await client.start()
            let asked = JSONValue.object(["id": .string("q9"), "kind": .string("confirm"), "text": .string("Send?")])
            let reply = Task { await engine.ask(asked, session: "broadcasts") }
            try await shown(live, "q9")
            live.answer(allow: true)
            #expect(await reply.value["text"]?.string == "ok")
        }
        try await step("an app the daemon does not verify as the owner's knows it") {
            for owner in [false, true] {
                let engine = ScriptedEngine()
                await engine.setOwner(owner)
                let app = AppModel(client: AppModel.engineClient(engine), host: FakeEngineHost())
                await app.startEngine()
                #expect(app.engineTakesAppForOwner == owner)
            }
        }
    }
}
