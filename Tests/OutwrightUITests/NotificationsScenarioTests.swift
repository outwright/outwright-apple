// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Synchronization
import Testing

@testable import OutwrightUI

/// The Notifications switch of an account, as the owner uses it: local notices where there is no
/// push, push where the engine offers it and the build includes it, the failures push can end in, the
/// switch while it is on its way, and the line under it. Each step has an account of its own on the one
/// engine.
@MainActor @Suite struct NotificationsScenarioTests {
    @MainActor private struct Rig {
        let world: NotificationsWorld
        var app: AppModel { world.app }
        var mail: FakeMailEngine { world.mail }

        func phone(push: Bool = true, allowed: Bool = true, tokenComes: Bool = true) {
            app.push.notifyPermission = { allowed }
            guard push else {
                app.push.support = nil
                return
            }
            app.push.support = PushSupport(
                askPermission: { allowed },
                registerForRemote: { [weak app] in
                    if tokenComes { Task { await app?.push.pushTokenArrived(Data([1, 2, 3])) } }
                })
        }

        /// A new account whose settings `change` sets, and its switch.
        func account(
            _ change: @escaping @Sendable (inout FakeAccounts, String) -> Void = { _, _ in }, pushIncluded: Bool? = nil
        ) async throws -> (id: String, model: NotificationsToggleModel) {
            let id = await mail.addAccount("a\(UUID().uuidString.prefix(8).lowercased())@example.org")
            await mail.changeAccounts { change(&$0, id) }
            await app.reloadEngineAccounts()
            let account = try #require(app.engineAccounts.first { $0.id == id })
            let model = NotificationsToggleModel(account: account, app: app, pushIncluded: pushIncluded)
            await model.load()
            return (id, model)
        }

        func switched(_ id: String) async -> Bool? { await mail.accountsFake.settings["notifications.\(id)"]?.bool }
        func pushOn(_ id: String) async -> Bool { await mail.accountsFake.push[id]?.enabled ?? false }
        func ended(_ model: NotificationsToggleModel) async throws {
            try await waitUntil("the switch ended") { !model.isWorking }
        }
    }

    @Test(.scenario) func theSwitchThroughAnOwnersSession() async throws {
        let base = try await NotificationsWorld.make(push: false)
        defer { base.world.close() }
        let rig = Rig(world: base)

        try await step("without push the switch starts off, and on is local notices and asks nothing of push") {
            let (id, model) = try await rig.account()
            #expect(!model.isOn)
            await model.set(true)
            #expect(model.isOn && model.isLocal && model.message == nil)
            #expect(await rig.switched(id) == true)
            #expect(await base.world.commands("push.enable").isEmpty)
        }
        try await step("an owner who has not let Outwright notify leaves it off, with or without push") {
            for push in [false, true] {
                rig.phone(push: push, allowed: false)
                let (id, model) = try await rig.account()
                await model.set(true)
                #expect(!model.isOn && model.message == .permissionDenied)
                #expect(await rig.switched(id) == nil)
            }
            rig.phone(push: false)
            let (_, refused) = try await rig.account { accounts, id in accounts.refusedSettings["notifications.\(id)"] = "declined" }
            await refused.set(true)
            #expect(!refused.isOn && refused.message == .notChanged)
        }
        try await step("a new account has its notifications switched on, if the owner allows") {
            let id = await rig.mail.addAccount("new@example.org")
            await rig.app.reloadEngineAccounts()
            let account = try #require(rig.app.engineAccounts.first { $0.id == id })
            await rig.app.setup.accountAdded(account)
            #expect(await rig.switched(id) == true)
            rig.phone(push: false, allowed: false)
            let denied = await rig.mail.addAccount("denied@example.org")
            await rig.app.reloadEngineAccounts()
            await rig.app.setup.accountAdded(try #require(rig.app.engineAccounts.first { $0.id == denied }))
            #expect(await rig.switched(denied) == nil)
            rig.phone(push: false)
        }
        rig.phone()
        try await step("an engine with no push, or a build without it, turns local on at once, with no wait for APNs") {
            await rig.mail.changeAccounts { $0.pushOffered = false }
            let (_, none) = try await rig.account()
            await none.set(true)
            #expect(none.isOn && none.isLocal && none.message == nil)
            let enables = await base.world.commands("push.enable")
            let tokens = await base.world.commands("push.token")
            #expect(enables.isEmpty && tokens.isEmpty)
            // A build that names a relay and an engine that has no push is our build's fault, reported
            // once and unseen by the owner; a build naming none has no push by design.
            let recorded = RecordedFaults()
            rig.app.modules.faults = Faults(sender: recorded)
            defer { rig.app.modules.faults = nil }
            let (_, quiet) = try await rig.account()
            await quiet.set(true)
            #expect(recorded.faults.isEmpty)
            rig.app.push.buildNamesRelay = true
            let (_, named) = try await rig.account()
            await named.set(true)
            #expect(named.isOn && named.isLocal && named.message == nil)
            #expect(recorded.faults.map(\.kind) == ["build.push.relay"])
            rig.app.push.buildNamesRelay = false
            await rig.mail.changeAccounts { $0.pushOffered = true }
            let (id, notIncluded) = try await rig.account(pushIncluded: false)
            await notIncluded.set(true)
            await notIncluded.load()
            #expect(notIncluded.isOn)
            #expect(await base.world.commands("push.enable").isEmpty)
            await notIncluded.set(false)
            let offAgain = await rig.switched(id)
            #expect(!notIncluded.isOn && offAgain == false)
        }
        try await step("push on goes through push.enable with the token, and off through push.disable") {
            let (id, model) = try await rig.account()
            #expect(!model.isOn)
            await model.set(true)
            try await rig.ended(model)
            #expect(model.isOn && !model.isLocal && model.message == nil)
            let order = await base.world.engine.commands.map(\.command).filter { $0 == "push.token" || $0 == "push.enable" }
            #expect(Set(order) == ["push.token", "push.enable"], "the switch does not wait for the token")
            let onNow = await rig.pushOn(id)
            let switchedNow = await rig.switched(id)
            #expect(onNow && switchedNow == true)
            await model.set(false)
            try await rig.ended(model)
            let pushStill = await rig.pushOn(id)
            let switchedOff = await rig.switched(id)
            #expect(!model.isOn && !pushStill && switchedOff == false)
        }
        try await step("a server that offers no push leaves the switch on with local notices, unsaid") {
            let (id, model) = try await rig.account { accounts, id in accounts.push[id] = .init(offered: false) }
            await model.set(true)
            try await rig.ended(model)
            try await waitUntil("local notices on") { model.isLocal }
            let local = await rig.switched(id)
            #expect(model.isOn && model.message == nil && local == true)
        }
        try await step("a refused switch on turns back off with the message its code gives") {
            let cases: [(String, NotificationsMessage)] = [
                ("push_limit", .limit), ("push_refused", .serverRefused), ("push_failed", .failed)
            ]
            for (code, message) in cases {
                let (id, model) = try await rig.account { accounts, id in accounts.enableFails[id] = code }
                await model.set(true)
                try await rig.ended(model)
                let kept = await rig.switched(id)
                #expect(!model.isOn && model.message == message && kept == nil)
            }
        }
        try await step("a fault of ours at the relay or the provider says so, and that we were told only when the report goes") {
            let faults = RecordedFaults()
            rig.app.modules.faults = Faults(sender: faults)
            defer { rig.app.modules.faults = nil }
            let kinds = [
                "push_relay_refused": "push.relay.refused", "push_relay_failed": "push.relay.server",
                "push_provider_refused": "graph.request"
            ]
            for (code, kind) in kinds {
                for reaches in [true, false] {
                    faults.reaches = reaches
                    let (id, model) = try await rig.account { accounts, id in accounts.enableFails[id] = code }
                    await model.set(true)
                    try await rig.ended(model)
                    let kept = await rig.switched(id)
                    #expect(!model.isOn && model.message == .ourFault(told: reaches) && kept == nil, "\(code) \(kind)")
                }
            }
            // The fault itself comes by broadcast and is reported once, whichever screen is open.
            faults.reaches = true
            let before = faults.faults.count
            await rig.mail.broadcastFault(kind: "push.relay.refused", detail: "HTTP 403")
            try await waitUntil("the fault reported") { faults.faults.count == before + 1 }
            #expect(faults.faults.last == Fault(kind: "push.relay.refused", detail: "HTTP 403"))
            // A broadcast the engine sends for the failed state carries the code, too.
            let (id, model) = try await rig.account { accounts, id in accounts.enableFails[id] = "push_relay_failed" }
            rig.app.push.pushWanted[id] = true
            await model.pushChanged(.failed(code: "push_relay_refused"))
            #expect(model.message == .ourFault(told: true))
        }
        try await step("a server that took push but never answered still has local notices, with why push is not on") {
            let guide = try #require(URL(string: "https://example.org/guide"))
            let (id, model) = try await rig.account { accounts, id in
                accounts.enableFails[id] = "push_not_set_up"
                accounts.push[id] = .init(guide: "https://example.org/guide")
            }
            await model.set(true)
            try await rig.ended(model)
            try await waitUntil("local notices on") { model.isLocal }
            let local = await rig.switched(id)
            #expect(model.isOn && model.message == .notSetUp(guide: guide) && local == true)
            let reopened = NotificationsToggleModel(
                account: try #require(rig.app.engineAccounts.first { $0.id == id }), app: rig.app)
            await reopened.load()
            #expect(reopened.isOn && reopened.isLocal)
            #expect(reopened.arrival(refreshOn: true) == .background(why: .notSetUp(guide: guide)), "the page opened again says why")
            let (offID, off) = try await rig.account()
            await rig.mail.broadcastPush(offID, "failed", code: "push_not_set_up")
            try await waitUntil("the broadcast ended") {
                rig.app.push.pushStates[offID] == .failed(code: "push_not_set_up")
                    && (rig.app.push.pushShowing[offID] ?? 0) == 0
            }
            let untouched = await rig.switched(offID)
            #expect(!off.isOn && untouched == nil, "a renewal's failure nobody asked for leaves a switch off alone")
        }
        try await step("the line under the switch says how new mail comes, and when it cannot") {
            let (_, pushed) = try await rig.account { accounts, id in accounts.push[id] = .init(enabled: true) }
            #expect(pushed.arrival(refreshOn: true) == .push)
            let (_, noPush) = try await rig.account { accounts, id in accounts.push[id] = .init(offered: false) }
            #expect(noPush.arrival(refreshOn: true) == nil, "off says nothing")
            await noPush.set(true)
            try await waitUntil("local notices on") { noPush.isLocal }
            #expect(noPush.arrival(refreshOn: true) == .background(why: .noServerPush))
            #expect(noPush.arrival(refreshOn: false) == .refreshOff(inSystem: false))
            rig.app.push.backgroundRefreshAllowed = { false }
            #expect(noPush.arrival(refreshOn: true) == .refreshOff(inSystem: true))
            rig.app.push.backgroundRefreshAllowed = { true }
            let guide = try #require(URL(string: "https://example.org/guide"))
            let (_, unset) = try await rig.account { accounts, id in
                accounts.enableFails[id] = "push_not_set_up"
                accounts.push[id] = .init(guide: "https://example.org/guide")
            }
            await unset.set(true)
            try await rig.ended(unset)
            try await waitUntil("local notices on") { unset.isLocal }
            #expect(unset.arrival(refreshOn: true) == .background(why: .notSetUp(guide: guide)))
            let (_, notIncluded) = try await rig.account(pushIncluded: false)
            await notIncluded.set(true)
            #expect(notIncluded.arrival(refreshOn: true) == .background(why: nil))
            rig.app.capabilities = .mac
            #expect(notIncluded.arrival(refreshOn: false) == .asItArrives, "the Mac's daemon needs no refresh")
            rig.app.capabilities = .phone
        }
        try await step("the switch works until the failure is shown, however slow the servers") {
            let (_, model) = try await rig.account { accounts, id in
                accounts.enableFails[id] = "push_not_set_up"
                accounts.push[id] = .init(guide: "https://example.org/guide")
            }
            await rig.mail.hold("push.outcome")
            await model.set(true)
            try await rig.mail.whenHeld("push.outcome")
            await rig.mail.hold("push.status")
            await rig.mail.release("push.outcome")
            try await rig.mail.whenHeld("push.status")
            #expect(model.isWorking)
            await rig.mail.release("push.status")
            try await rig.ended(model)
            #expect(model.message != nil)
        }
        try await step("a switch waiting for a token APNs never gives ends as failed") {
            rig.phone(tokenComes: false)
            await rig.mail.changeAccounts { $0.token = nil }
            let (id, model) = try await rig.account()
            await model.set(true)
            try await waitUntil("the switch waits for the token") {
                rig.app.push.pushStates[id] == .failed(code: "no_device_token")
            }
            #expect(model.isWorking)
            rig.app.push.pushRegistrationFailed()
            try await rig.ended(model)
            #expect(!model.isOn && model.message == .failed)
            rig.phone()
        }
        try await step("push dropped is said, and the switch stays on while push is on") {
            let (id, dropped) = try await rig.account { accounts, id in
                accounts.push[id] = .init(addressDropped: true)
                accounts.settings["notifications.\(id)"] = .bool(true)
            }
            let droppedOff = await rig.switched(id)
            #expect(!dropped.isOn && dropped.message == .dropped && droppedOff == false)
            let (_, pushed) = try await rig.account { accounts, id in accounts.push[id] = .init(enabled: true) }
            #expect(pushed.isOn && !pushed.isLocal)
        }
        try await step("switching push off says it is working until the servers answer, and a refused one still turns off with a message") {
            let (_, model) = try await rig.account { accounts, id in accounts.push[id] = .init(enabled: true) }
            await rig.mail.hold("push.outcome")
            #expect(model.isOn && !model.isWorking)
            await model.set(false)
            try await rig.mail.whenHeld("push.outcome")
            #expect(model.isWorking && !model.isOn)
            await rig.mail.release("push.outcome")
            try await rig.ended(model)
            await model.set(true)
            try await rig.ended(model)
            #expect(model.isOn)
            let (_, refused) = try await rig.account { accounts, id in
                accounts.push[id] = .init(enabled: true)
                accounts.disableFails[id] = "push_refused"
            }
            await refused.set(false)
            try await rig.ended(refused)
            #expect(!refused.isOn && refused.message == .failed)
        }
        try await step("the switch shows on its way at once, a page opened meanwhile shows it too, and the broadcast ends it") {
            let (id, model) = try await rig.account()
            await rig.mail.hold("push.outcome")
            await model.set(true)
            #expect(model.isOn && model.isWorking)
            #expect(await base.world.commands("push.enable").last?.params["wait"] == "no")
            try await rig.mail.whenHeld("push.outcome")
            #expect(model.isOn && model.isWorking && model.message == nil)
            let account = try #require(rig.app.engineAccounts.first { $0.id == id })
            let reopened = NotificationsToggleModel(account: account, app: rig.app)
            await reopened.load()
            #expect(reopened.isOn && reopened.isWorking)
            await rig.mail.release("push.outcome")
            try await rig.ended(reopened)
            #expect(reopened.isOn && !reopened.isWorking && !reopened.isLocal)
            let onNow = await rig.pushOn(id)
            let switchedNow = await rig.switched(id)
            #expect(onNow && switchedNow == true)
        }
        try await step("push the engine turned on by itself is on in the switch, and a failed enable ends on its failure") {
            let (id, model) = try await rig.account()
            await rig.mail.setPush(id, enabled: true)
            await rig.mail.broadcastPush(id, "on")
            try await waitUntil("the switch on") { model.isOn }
            #expect(!model.isLocal && !model.isWorking)
            let (failedID, failing) = try await rig.account { accounts, id in accounts.enableFails[id] = "push_limit" }
            await rig.mail.hold("push.outcome")
            await failing.set(true)
            try await rig.mail.whenHeld("push.outcome")
            #expect(failing.isOn && failing.isWorking && failing.message == nil)
            await rig.mail.release("push.outcome")
            try await waitUntil("the failure") { failing.message == .limit }
            let notKept = await rig.switched(failedID)
            #expect(!failing.isOn && !failing.isWorking && notKept == nil)
        }
        try await step("a phone suspended while the owner switches on holds the call there, and the return ends it") {
            let (id, model) = try await rig.account()
            await rig.app.sceneChanged(toActive: false, grace: .seconds(5)).value
            let switching = Task { await model.set(true) }
            try await waitUntilAsync("the call held by the engine") { await base.world.engine.heldCommands > 0 }
            #expect(model.message == nil)
            await rig.app.sceneChanged(toActive: true).value
            _ = try await finished(switching, "the switch on")
            try await rig.ended(model)
            let pushed = await rig.pushOn(id)
            #expect(model.isOn && model.message == nil && pushed)
        }
    }

    private static func launch(_ rig: Rig) async -> Int {
        let before = await rig.world.world.commands("push.renew").count
        await rig.app.push.renewPush()
        await rig.app.push.movePushToLocalWhereNotIncluded()
        return await rig.world.world.commands("push.renew").count - before
    }

    /// How often an app without push asks to notify as it starts on Anna's account, her switch on or off.
    private static func asksAtStart(switchedOn: Bool, buildAsks: Bool = true, starts: Int = 1) async throws -> Int {
        let asked = Counter()
        let world = try await MailWorld.make(prepare: { app in
            app.push.notifyAtStart.enabled = buildAsks
            app.push.notifyPermission = {
                asked.add()
                return true
            }
        }) { mail in
            let anna = await mail.addAccount("anna@example.org")
            await mail.changeAccounts { $0.settings["notifications.\(anna)"] = .bool(switchedOn) }
        }
        defer { world.close() }
        await world.app.push.notifyAtStart.task?.value
        for _ in 1..<starts {
            await world.app.engineAnswered()
            await world.app.push.notifyAtStart.task?.value
        }
        return asked.count
    }

    @Test(.scenario) func theOwnerIsAskedToNotifyAtStartOnlyWherePushCannotAsk() async throws {
        try await step("an app without push asks once as it starts with a switch on, and never again in the run") {
            let once = try await Self.asksAtStart(switchedOn: true)
            let still = try await Self.asksAtStart(switchedOn: true, starts: 3)
            #expect(once == 1 && still == 1)
        }
        try await step("with every switch off, or in a build that asks at the switch, nothing is asked") {
            let off = try await Self.asksAtStart(switchedOn: false)
            let atSwitch = try await Self.asksAtStart(switchedOn: true, buildAsks: false)
            #expect(off == 0 && atSwitch == 0)
        }
    }

    @Test(.scenario) func pushNotIncludedGoesOverToLocalNotices() async throws {
        let base = try await NotificationsWorld.make()
        defer { base.world.close() }
        let rig = Rig(world: base)
        func logFor(_ id: String) async -> [String] {
            await rig.mail.accountsFake.log.filter { $0.hasSuffix(id) }
        }
        func move(
            included: Bool?, pushed: Bool = true, refuse: Bool = false, includedFails: Bool = false, localRefused: Bool = false
        ) async throws -> String {
            // The account the move is about is the only one with push on.
            await rig.mail.changeAccounts { accounts in for key in accounts.push.keys { accounts.push[key] = nil } }
            let (id, _) = try await rig.account { accounts, id in
                accounts.push[id] = .init(enabled: pushed)
                if localRefused { accounts.refusedSettings["notifications.\(id)"] = "storage" }
                if refuse { accounts.failing["push.disable"] = "push_refused" }
                if includedFails { accounts.failing["push.included"] = "storage" }
            }
            rig.app.modules.offering = included.map { FakeOffering(pushIncluded: $0) }
            await rig.app.push.movePushToLocalWhereNotIncluded()
            await rig.mail.changeAccounts { accounts in
                accounts.failing["push.disable"] = nil
                accounts.failing["push.included"] = nil
                accounts.refusedSettings = [:]
            }
            return id
        }

        try await step("push on where it is not included goes over to local notices, local first so a stop leaves one of them") {
            let id = try await move(included: false)
            let pushLeft = await rig.pushOn(id)
            let localOn = await rig.switched(id)
            #expect(!pushLeft && localOn == true)
            #expect(await logFor(id) == ["set notifications.\(id)", "push.disable \(id)"])
            let disables = await base.world.commands("push.disable").filter { $0.params["account"] == id }
            #expect(!disables.isEmpty && disables.allSatisfy { $0.params["wait"] == "no" }, "never waits for the relay")
        }
        try await step("push where it is included stays, and an account without push is left") {
            let id = try await move(included: true)
            let stays = await rig.pushOn(id)
            let untouched = await rig.switched(id)
            #expect(stays && untouched == nil)
            let none = try await move(included: false, pushed: false)
            let noneSwitched = await rig.switched(none)
            let noneDisabled = await base.world.commands("push.disable").filter { $0.params["account"] == none }
            #expect(noneSwitched == nil && noneDisabled.isEmpty)
        }
        try await step("a push that cannot be turned off still turns local on, and a local switch that cannot be kept leaves push on") {
            let id = try await move(included: false, refuse: true)
            #expect(await rig.switched(id) == true)
            let kept = try await move(included: false, localRefused: true)
            #expect(await rig.pushOn(kept))
            #expect(await base.world.commands("push.disable").filter { $0.params["account"] == kept }.isEmpty)
        }
        try await step("the engine is told whether push is included, and when it could not be told nothing moves") {
            _ = try await move(included: false)
            #expect(await rig.mail.accountsFake.pushIncluded == "no")
            _ = try await move(included: true)
            #expect(await rig.mail.accountsFake.pushIncluded == "yes")
            _ = try await move(included: nil)
            #expect(await rig.mail.accountsFake.pushIncluded == "yes", "a build with no offering includes everything")
            let stuck = try await move(included: false, includedFails: true)
            #expect(await rig.pushOn(stuck))
            #expect(await base.world.commands("push.disable").filter { $0.params["account"] == stuck }.isEmpty)
        }
        try await step("push is renewed once the engine is told, and not again when the engine already held it") {
            await rig.mail.changeAccounts { accounts in for key in accounts.push.keys { accounts.push[key] = nil } }
            rig.app.modules.offering = FakeOffering(pushIncluded: true)
            await rig.mail.changeAccounts { $0.pushIncluded = "yes" }
            #expect(await Self.launch(rig) == 1, "told as the engine held it: the launch's renewal was right")
            await rig.mail.changeAccounts { $0.pushIncluded = "no" }
            #expect(await Self.launch(rig) == 2, "told otherwise: renewed again")
            await rig.mail.changeAccounts { $0.pushIncluded = "yes"; $0.includedAnswersChanged = false }
            #expect(await Self.launch(rig) == 2, "an engine that does not say whether it changed is renewed again")
            await rig.mail.changeAccounts { $0.pushIncluded = nil; $0.includedAnswersChanged = true }
            #expect(await Self.launch(rig) == 2, "an engine that forgot what it was told")
        }
    }

    @Test(.scenario) func theBellAndItsEnd() async throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let defaults = try #require(UserDefaults(suiteName: "dnd-\(UUID().uuidString)"))

        try await step("do not disturb ends by itself, and until tomorrow is eight the next morning") {
            let hour = DoNotDisturb.untilOneHour(from: start)
            #expect(hour.isActive(at: start) && hour.isActive(at: start.addingTimeInterval(3_599)))
            #expect(!hour.isActive(at: start.addingTimeInterval(3_601)) && !DoNotDisturb().isActive(at: start))
            let evening = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 22, minute: 30)))
            let tomorrow = DoNotDisturb.untilTomorrowMorning(from: evening, calendar: calendar)
            let morning = try #require(tomorrow.until)
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: morning)
            #expect((parts.day, parts.hour, parts.minute) == (17, 8, 0))
            #expect(tomorrow.choice(at: evening) == .tomorrowMorning)
            #expect(tomorrow.choice(at: morning.addingTimeInterval(-1_800)) == .tomorrowMorning)
            #expect(tomorrow.choice(at: morning.addingTimeInterval(1)) == nil)
            #expect(DoNotDisturb.untilOneHour(from: evening).choice(at: evening) == .oneHour)
            #expect(DoNotDisturb().choice(at: evening) == nil)
        }
        try await step("the choice is kept in the shared defaults, and a value stored before it was kept still reads") {
            #expect(!DoNotDisturbDefaults.load(from: defaults).isActive(at: start))
            let tomorrow = DoNotDisturb.untilTomorrowMorning(from: start, calendar: calendar)
            DoNotDisturbDefaults.save(tomorrow, to: defaults)
            let until = try #require(tomorrow.until)
            #expect(DoNotDisturbDefaults.load(from: defaults).choice(at: until.addingTimeInterval(-60)) == .tomorrowMorning)
            let old = Data(#"{"until":\#(start.addingTimeInterval(7_200).timeIntervalSinceReferenceDate)}"#.utf8)
            defaults.set(old, forKey: DoNotDisturb.defaultsKey)
            let read = DoNotDisturbDefaults.load(from: defaults)
            #expect(read.until == start.addingTimeInterval(7_200))
            #expect(read.choice(at: start) == .tomorrowMorning && read.choice(at: start.addingTimeInterval(3_700)) == .oneHour)
            defaults.removeObject(forKey: DoNotDisturb.defaultsKey)
        }

        let world = try await MailWorld.make()
        defer { world.close() }
        let app = world.app
        try await step("the bell writes the stored value, plans the reminders again, and the engine keeps it") {
            let hour = DoNotDisturb.untilOneHour(from: start)
            let until = try #require(hour.until)
            let clock = StillClock(start)
            app.now = { clock.date }
            // The bell's end is waited for until the test says it has come.
            let ended = TestGate()
            defer { ended.open() }
            app.push.doNotDisturbWait = { until in
                await ended.wait()
                clock.move(to: until.addingTimeInterval(1))
            }
            app.push.setDoNotDisturb(hour, defaults: defaults)
            #expect(app.push.doNotDisturbValue.isActive(at: start))
            await app.push.doNotDisturbReplan?.value
            #expect(await world.commands("sync.reminders_again").count == 1)
            var sets = await world.engine.settingsRequests.filter { $0["key"]?.string == "do_not_disturb" }
            #expect(sets.last?["value"]?.string == ISO8601DateFormatter().string(from: until))
            ended.open()
            await app.push.doNotDisturbEnd?.value
            await app.push.doNotDisturbReplan?.value
            #expect(!app.push.doNotDisturbValue.isActive(at: clock.date))
            #expect(await world.commands("sync.reminders_again").count == 2)
            app.push.setDoNotDisturb(DoNotDisturb(), defaults: defaults)
            await app.push.doNotDisturbReplan?.value
            #expect(await world.commands("sync.reminders_again").count == 3)
            sets = await world.engine.settingsRequests.filter { $0["key"]?.string == "do_not_disturb" }
            #expect(sets.last?["value"]?.string == "")
            #expect(!app.push.doNotDisturb(defaults: defaults).isActive(at: Date()))
        }
        try await step("notifications allowed since the app last looked hand the reminders over again (#322)") {
            let allowed = Mutex<Bool?>(nil)
            app.push.notifyAllowed = { allowed.withLock { $0 } }
            let before = await world.commands("sync.reminders_again").count
            // A phone that cannot tell hands nothing over.
            app.push.cameToFront()
            await app.push.allowedLook?.value
            #expect(await world.commands("sync.reminders_again").count == before, "cannot tell: nothing")
            // The question answered before the app first looked (a slow launch): the reminders handed
            // over while it was open were refused, so they go again, once.
            allowed.withLock { $0 = true }
            app.push.cameToFront()
            app.push.cameToFront()
            await app.push.allowedLook?.value
            #expect(await world.commands("sync.reminders_again").count == before + 1, "allowed at the first look: once")
            allowed.withLock { $0 = false }
            app.push.cameToFront()
            await app.push.allowedLook?.value
            #expect(await world.commands("sync.reminders_again").count == before + 1, "not allowed: nothing to hand over")
            // The owner answered the question (or turned them on in Settings) and came back.
            allowed.withLock { $0 = true }
            app.push.cameToFront()
            await app.push.allowedLook?.value
            #expect(await world.commands("sync.reminders_again").count == before + 2, "allowed now: handed over again")
            app.push.cameToFront()
            await app.push.allowedLook?.value
            #expect(await world.commands("sync.reminders_again").count == before + 2, "still allowed: nothing more")
            // The owner's yes to the question hands them over again, whether or not the app left the front.
            app.push.notificationsGranted()
            await app.push.allowedLook?.value
            #expect(await world.commands("sync.reminders_again").count == before + 3, "the yes: handed over again")
        }
        try await step("a bell the engine refuses to keep is told, and the next one it keeps clears that") {
            await world.mail.changeAccounts { $0.refusedSettings["do_not_disturb"] = "server_failed" }
            app.push.setDoNotDisturb(.untilOneHour(from: Date()), defaults: defaults)
            await app.push.doNotDisturbReplan?.value
            #expect(app.push.doNotDisturbNotTold)
            await world.mail.changeAccounts { $0.refusedSettings["do_not_disturb"] = nil }
            app.push.setDoNotDisturb(DoNotDisturb(), defaults: defaults)
            await app.push.doNotDisturbReplan?.value
            #expect(!app.push.doNotDisturbNotTold)
        }
        try await step("the engine hears the bell as the app starts too, off clearing what it kept") {
            let hour = DoNotDisturb.untilOneHour(from: Date())
            let until = try #require(hour.until)
            let stale = ISO8601DateFormatter().string(from: until.addingTimeInterval(7_200))
            for (bell, told) in [(hour, ISO8601DateFormatter().string(from: until)), (DoNotDisturb(), "")] {
                let started = try await MailWorld.make(prepare: { $0.push.doNotDisturbValue = bell }) { mail in
                    await mail.changeAccounts { $0.settings["do_not_disturb"] = .string(stale) }
                }
                defer { started.close() }
                var sets: [JSONValue] = []
                try await started.until("the bell told the engine") {
                    sets = await started.engine.settingsRequests.filter { $0["key"]?.string == "do_not_disturb" }
                    return !sets.isEmpty
                }
                #expect(sets.last?["value"]?.string == told)
            }
        }
    }
}

/// A clock a test moves by hand.
private final class StillClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ date: Date) { value = date }

    var date: Date { lock.withLock { value } }

    func move(to date: Date) { lock.withLock { value = date } }
}
