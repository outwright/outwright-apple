// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightUI

/// Counts calls, from any thread.
final class Counter: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    func add() { value.withLock { $0 += 1 } }
}

/// The Notifications switch over the engine: push (`push.*`) where the engine offers it, the
/// `notifications.<account>` setting for the switch itself.
@MainActor struct NotificationsWorld {
    let world: MailWorld
    let anna: String

    var app: AppModel { world.app }
    var mail: FakeMailEngine { world.mail }

    /// `push`: the phone can push (a relay); `offered`: the engine offers push, and for Anna;
    /// `allowed`: the owner lets Outwright notify. Registering for remote notifications has APNs
    /// hand over a token at once.
    static func make(
        push: Bool = true, offered: Bool = true, allowed: Bool = true,
        _ change: @escaping @Sendable (inout FakeAccounts, String) -> Void = { _, _ in }
    ) async throws -> NotificationsWorld {
        var anna = ""
        let registered = Counter()
        let world = try await MailWorld.make(prepare: { app in
            app.push.notifyPermission = { allowed }
            if push {
                app.push.support = PushSupport(
                    askPermission: { allowed },
                    registerForRemote: { [weak app] in
                        registered.add()
                        Task { await app?.push.pushTokenArrived(Data([1, 2, 3])) }
                    })
            }
        }) { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { accounts in
                accounts.pushOffered = offered
                change(&accounts, id)
            }
        }
        return NotificationsWorld(world: world, anna: anna)
    }

    func model(pushIncluded: Bool? = nil) throws -> NotificationsToggleModel {
        let account = try #require(app.engineAccounts.first { $0.id == anna })
        return NotificationsToggleModel(account: account, app: app, pushIncluded: pushIncluded)
    }

    /// The switch as the engine keeps it.
    func switched() async -> Bool? {
        await mail.accountsFake.settings["notifications.\(anna)"]?.bool
    }

    func pushOn() async -> Bool {
        await mail.accountsFake.push[anna]?.enabled ?? false
    }
}

@MainActor @Suite struct NotificationsToggleTests {
    /// Where there is no push to ask through (the Mac), accounts whose switch is already on when the
    /// app starts (set up by the command line, or before this app) have the owner asked to let
    /// Outwright notify; without it every notice is dropped.
    @Test func startingWithAnAccountsNotificationsOnAsksToNotify() async throws {
        #expect(try await Self.asksAtStart(switchedOn: true) == 1)
    }

    /// With every switch off there is nothing to notify of, and nothing is asked.
    @Test func startingWithNotificationsOffAsksNothing() async throws {
        #expect(try await Self.asksAtStart(switchedOn: false) == 0)
    }

    /// A build that asks at the switch only (the phone's) asks nothing as it starts, so no prompt
    /// comes up at launch.
    @Test func aBuildThatAsksAtTheSwitchAsksNothingAtStart() async throws {
        #expect(try await Self.asksAtStart(switchedOn: true, buildAsks: false) == 0)
    }

    /// The engine answering again (a reconnect, a resume) asks no more: once a run.
    @Test func theAskIsMadeOnceARun() async throws {
        #expect(try await Self.asksAtStart(switchedOn: true, starts: 3) == 1)
    }

    /// How often an app without push asks to notify as it starts on Anna's account, her switch on or off.
    static func asksAtStart(switchedOn: Bool, buildAsks: Bool = true, starts: Int = 1) async throws -> Int {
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
        await world.app.push.notifyAtStart.task?.value
        for _ in 1..<starts {
            await world.app.engineAnswered()
            await world.app.push.notifyAtStart.task?.value
        }
        return asked.count
    }

    @Test func switchStartsOffWithoutPush() async throws {
        let world = try await NotificationsWorld.make(push: false)
        let model = try world.model()
        await model.load()
        #expect(!model.isOn)
    }

    @Test func onWithoutPushTurnsLocalOn() async throws {
        let world = try await NotificationsWorld.make(push: false)
        let model = try world.model()
        await model.load()
        await model.set(true)
        #expect(model.isOn)
        #expect(model.isLocal)
        #expect(await world.switched() == true)
        #expect(await world.world.commands("push.enable").isEmpty)
    }

    /// The Notifications switch on an account push offers turns push on through `push.enable`,
    /// after the engine was given the APNs token; off turns it off through `push.disable`.
    @Test func testPushEnable() async throws {
        let world = try await NotificationsWorld.make()
        let model = try world.model()
        await model.load()
        #expect(!model.isOn)
        await model.set(true)
        #expect(model.isOn)
        #expect(!model.isLocal)
        #expect(model.message == nil)
        let order = await world.world.engine.commands.map(\.command)
            .filter { $0 == "push.token" || $0 == "push.enable" }
        #expect(order == ["push.token", "push.enable"])
        #expect(await world.world.commands("push.enable").first?.params["account"] == world.anna)
        #expect(await world.pushOn())
        #expect(await world.switched() == true)
        await model.set(false)
        #expect(!model.isOn)
        #expect(await !world.pushOn())
        #expect(await world.switched() == false)
    }

    @Test func onWithoutPushIncludedUsesLocalEvenWherePushIsOffered() async throws {
        let world = try await NotificationsWorld.make()
        let model = try world.model(pushIncluded: false)
        await model.load()
        await model.set(true)
        await model.load()
        #expect(model.isOn)
        #expect(await world.world.commands("push.enable").isEmpty)
        await model.set(false)
        #expect(!model.isOn)
        #expect(await world.switched() == false)
    }

    @Test func pushIncludedAgainOffersPushOnTheNextTurnOn() async throws {
        let world = try await NotificationsWorld.make()
        let without = try world.model(pushIncluded: false)
        await without.load()
        await without.set(true)
        await without.set(false)
        let with = try world.model(pushIncluded: true)
        await with.load()
        await with.set(true)
        #expect(await world.pushOn())
    }

    /// An engine that offers no push (no relay) on a phone that could push: on is local notices at
    /// once, with no wait for APNs and no `push.enable`.
    @Test func anEngineWithoutPushUsesLocalOnAPhoneThatCouldPush() async throws {
        let world = try await NotificationsWorld.make(offered: false)
        let model = try world.model()
        await model.load()
        await model.set(true)
        #expect(model.isOn)
        #expect(model.isLocal)
        #expect(model.message == nil)
        #expect(await world.switched() == true)
        #expect(await world.world.commands("push.enable").isEmpty)
        #expect(await world.world.commands("push.token").isEmpty)
    }

    /// Whether the account's server offers push is asked by switching push on (`push.enable`), and
    /// nowhere else; a server that offers none leaves the switch on with local notices, unsaid.
    @Test func anAccountPushIsNotOfferedForUsesLocal() async throws {
        let world = try await NotificationsWorld.make { accounts, anna in accounts.push[anna] = .init(offered: false) }
        let model = try world.model()
        await model.load()
        await model.set(true)
        #expect(model.isOn)
        #expect(model.isLocal)
        #expect(model.message == nil)
        #expect(await world.switched() == true)
        #expect(await world.world.commands("push.enable").count == 1)
    }

    @Test func deniedPermissionLeavesItOff() async throws {
        for push in [false, true] {
            let world = try await NotificationsWorld.make(push: push, allowed: false)
            let model = try world.model()
            await model.load()
            await model.set(true)
            #expect(!model.isOn)
            #expect(model.message == .permissionDenied)
            #expect(await world.switched() == nil)
            #expect(await world.world.commands("push.enable").isEmpty)
        }
    }

    @Test func aRefusedSettingSaysNotChanged() async throws {
        let world = try await NotificationsWorld.make(push: false) { accounts, anna in
            accounts.refusedSettings["notifications.\(anna)"] = "declined"
        }
        let model = try world.model()
        await model.load()
        await model.set(true)
        #expect(!model.isOn)
        #expect(model.message == .notChanged)
    }

    @Test func aRefusedSwitchOnTurnsItBackOffWithItsMessage() async throws {
        let cases: [(String, NotificationsMessage)] = [
            ("push_limit", .limit), ("push_refused", .serverRefused), ("push_failed", .failed)
        ]
        for (code, message) in cases {
            let world = try await NotificationsWorld.make { accounts, anna in accounts.enableFails[anna] = code }
            let model = try world.model()
            await model.load()
            await model.set(true)
            #expect(!model.isOn)
            #expect(model.message == message)
            #expect(await world.switched() == nil)
        }
    }

    @Test func notSetUpCarriesTheGuide() async throws {
        let guide = try #require(URL(string: "https://example.org/guide"))
        let world = try await NotificationsWorld.make { accounts, anna in
            accounts.enableFails[anna] = "push_not_set_up"
            accounts.push[anna] = .init(guide: "https://example.org/guide")
        }
        let model = try world.model()
        await model.load()
        await model.set(true)
        #expect(!model.isOn)
        #expect(model.message == .notSetUp(guide: guide))
    }

    @Test func droppedPushIsSaid() async throws {
        let world = try await NotificationsWorld.make { accounts, anna in
            accounts.push[anna] = .init(addressDropped: true)
            accounts.settings["notifications.\(anna)"] = .bool(true)
        }
        let model = try world.model()
        await model.load()
        #expect(!model.isOn)
        #expect(model.message == .dropped)
        #expect(await world.switched() == false)
    }

    @Test func theSwitchStaysOnWhilePushIsOn() async throws {
        let world = try await NotificationsWorld.make { accounts, anna in
            accounts.push[anna] = .init(enabled: true)
        }
        let model = try world.model()
        await model.load()
        #expect(model.isOn)
        #expect(!model.isLocal)
    }

    /// Switching push off waits for the servers: meanwhile the switch is off and says it is working
    /// (the spinner beside it), and it is ready again once they have answered.
    @Test func switchingOffSaysItIsWorkingUntilTheServersAnswer() async throws {
        let world = try await NotificationsWorld.make { accounts, anna in
            accounts.push[anna] = .init(enabled: true)
        }
        await world.mail.hold("push.disable")
        let model = try world.model()
        await model.load()
        #expect(model.isOn && !model.isWorking)
        let switching = Task { await model.set(false) }
        try await world.mail.whenHeld("push.disable")
        #expect(model.isWorking && !model.isOn)
        await world.mail.release("push.disable")
        await switching.value
        #expect(!model.isWorking && !model.isOn)
        await model.set(true)
        #expect(model.isOn)
    }

    @Test func aRefusedSwitchOffTurnsOffWithMessage() async throws {
        let world = try await NotificationsWorld.make { accounts, anna in
            accounts.push[anna] = .init(enabled: true)
            accounts.disableFails[anna] = "push_refused"
        }
        let model = try world.model()
        await model.load()
        await model.set(false)
        #expect(!model.isOn)
        #expect(model.message == .failed)
    }

    @Test func addingAnAccountSwitchesItsNotificationsOn() async throws {
        let world = try await NotificationsWorld.make(push: false)
        let anna = try #require(world.app.engineAccounts.first)
        await world.app.setup.accountAdded(anna)
        #expect(await world.switched() == true)
    }

    @Test func deniedPermissionLeavesANewAccountsOff() async throws {
        let world = try await NotificationsWorld.make(push: false, allowed: false)
        let anna = try #require(world.app.engineAccounts.first)
        await world.app.setup.accountAdded(anna)
        #expect(await world.switched() == nil)
    }
}
