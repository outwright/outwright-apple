// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// An account's settings change on the engine: the screens send what the owner changed, and show
/// the settings the engine answers.
@MainActor @Suite struct AccountSettingsTests {
    /// The account's signature edited in settings goes to the engine as `signature.<account>`, and
    /// is read from there again.
    @Test func testSignatureSettingThroughEngine() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { $0.settings["signature.\(id)"] = .string("Anna") }
        }
        #expect(await world.app.settings.signature(of: anna) == "Anna")
        try await world.app.settings.setSignature("Anna\nExempel AB", for: anna)
        let sets = await world.engine.settingsRequests.filter { $0["key"]?.string == "signature.\(anna)" }
        #expect(sets.map { $0["operation"]?.string } == ["settings.set"])
        #expect(sets.first?["value"]?.string == "Anna\nExempel AB")
        #expect(await world.app.settings.signature(of: anna) == "Anna\nExempel AB")
    }

    /// Settings › Signature opens on the default account, and on the first one while none is chosen
    /// or the chosen one is gone; an account already chosen there stays while it is there.
    @Test func theSignaturePageOpensOnTheDefaultAccount() async throws {
        var (anna, bo) = ("", "")
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            bo = await mail.addAccount("bo@example.org")
        }
        let draft = SignatureDraft(app: world.app)
        draft.choose(defaultAccount: bo)
        #expect(draft.account == bo)
        draft.account = anna
        draft.choose(defaultAccount: bo)
        #expect(draft.account == anna, "a choice made on the page stays")
        let fresh = SignatureDraft(app: world.app)
        fresh.choose(defaultAccount: "gone@example.org")
        #expect(fresh.account == world.app.engineAccounts.first?.id)
    }

    /// The phone's default signature is the engine's own default (`default_signature`), told it at
    /// each start of the engine where it holds another, and left alone where it holds it.
    @Test func theEngineKeepsThePhonesDefaultSignature() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        let told = await world.engine.settingsRequests.filter { $0["operation"]?.string == "settings.set" }
        #expect(told.map { $0["key"]?.string } == ["default_signature"])
        #expect(told.first?["value"]?.string == DefaultSignature.text)

        let again = try await MailWorld.make { mail in
            await mail.changeAccounts { $0.settings["default_signature"] = .string(DefaultSignature.text) }
        }
        #expect(await again.engine.settingsRequests.allSatisfy { $0["operation"]?.string != "settings.set" })
    }

    /// The Mac's daemon has a default of its own (the Mac's): the Mac app never tells it the phone's.
    @Test func theMacLeavesTheDaemonsDefaultSignatureAlone() async throws {
        let world = try await MailWorld.make(starts: false) { app in app.capabilities = .mac }
        await world.app.startEngine()
        #expect(await world.engine.settingsRequests.allSatisfy { $0["key"]?.string != "default_signature" })
    }

    @Test func aNewNameGoesToTheEngineAndShows() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in anna = await mail.addAccount("anna@example.org") }
        try await world.app.settings.updateAccount(anna, AccountNames(name: "Work"))
        try await world.app.settings.updateAccount(anna, AccountNames(senderName: "Anna Lind", initials: "AL"))
        let updates = await world.commands("accounts.set").map(\.params)
        #expect(
            updates == [
                ["account": anna, "name": "Work"],
                ["account": anna, "sender_name": "Anna Lind", "initials": "AL"]
            ])
        let account = try #require(world.app.engineAccounts.first)
        #expect(account.name == "Work" && account.senderName == "Anna Lind" && account.initials == "AL")
    }

    /// The owner's own message goes out under the account's sender name, never what the account is called.
    @Test func mailIsWrittenUnderTheSenderName() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in anna = await mail.addAccount("anna@example.org") }
        try await world.app.settings.updateAccount(anna, AccountNames(name: "Work", senderName: "Anna Lind"))
        #expect(world.app.composeAccounts.first?.name == "Anna Lind")
        #expect(world.app.composeAccounts.first?.initials == "W")
    }

    @Test func aPasswordTheServersRefuseIsSaidSo() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in anna = await mail.addAccount("anna@example.org") }
        await #expect(throws: AccountSettingsError.refused) { try await world.app.settings.changePassword("wrong", for: anna) }
        try await world.app.settings.changePassword("secret", for: anna)
        #expect(await world.commands("accounts.set").map { $0.params["password"] } == ["wrong", "secret"])
    }

    @Test func removingAnAccountSwitchesItsPushOffFirst() async throws {
        var anna = ""
        let world = try await MailWorld.make(prepare: { $0.push.support = PushSupport(askPermission: { true }, registerForRemote: {}) }) {
            mail in
            anna = await mail.addAccount("anna@example.org")
            await mail.addAccount("bo@example.org")
        }
        world.app.open(await world.mail.folder(anna, .inbox))
        try await world.app.settings.removeAccount(anna)
        let order = await world.engine.commands.map(\.command).filter { $0 == "push.disable" || $0 == "accounts.remove" }
        // Switched off while the account, and so its password, was still there to reach the server with.
        #expect(order == ["push.disable", "accounts.remove"])
        #expect(world.app.engineAccounts.map(\.address) == ["bo@example.org"])
        #expect(world.app.scope == .allAccounts)
    }

    /// While the engine deletes the account's mail, the app names the account being removed, so
    /// every page of it shows it waiting; once done, nothing is.
    @Test func anAccountBeingRemovedIsNamedUntilItIsGone() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in anna = await mail.addAccount("anna@example.org") }
        await world.mail.hold("accounts.remove")
        let removing = Task { try await world.app.settings.removeAccount(anna) }
        try await world.mail.whenHeld("accounts.remove")
        #expect(world.app.settings.removal?.account == anna)
        await world.mail.release("accounts.remove")
        try await removing.value
        #expect(world.app.settings.removal == nil)
        #expect(world.app.engineAccounts.isEmpty)
    }

    /// A removal cut off (the phone app suspended while the engine deleted the mail) is no failure:
    /// the account is listed apart as being removed, and its removal is finished once the engine
    /// answers again.
    @Test func aRemovalCutOffIsFinishedWhenTheEngineAnswersAgain() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            await mail.addAccount("bo@example.org")
            let id = anna
            await mail.changeAccounts { $0.cutRemovals.insert(id) }
        }
        try await world.app.settings.removeAccount(anna)
        #expect(world.app.engineAccounts.map(\.address) == ["bo@example.org"])
        #expect(world.app.engineLeaving.map(\.id) == [anna])
        #expect(world.app.engineLeaving.first?.progress == RemoveProgress(deleted: 100, total: 1000))
        world.app.engineAnsweredAgain()
        try await waitUntil { world.app.engineLeaving.isEmpty && world.app.settings.removal == nil }
        #expect(await world.commands("accounts.remove").map { $0.params["id"] } == [anna, anna])
    }

    /// A removal the app's suspension cut off is no failure either, though the engine cannot be
    /// asked meanwhile: the removal goes on once it answers again.
    @Test func aRemovalCutOffBySuspensionIsNoFailure() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { $0.cutRemovals.insert(id) }
        }
        await world.mail.hold("accounts.remove")
        let removing = Task { try await world.app.settings.removeAccount(anna) }
        try await world.mail.whenHeld("accounts.remove")
        world.app.engineSuspended = true
        await world.mail.release("accounts.remove")
        try await removing.value
        world.app.engineSuspended = false
        world.app.engineAnsweredAgain()
        try await waitUntil {
            world.app.engineLeaving.isEmpty && world.app.engineAccounts.isEmpty && world.app.settings.removal == nil
        }
    }

    /// A removal under way is never joined by another: while push is switched off for the account
    /// being removed, finishing the removals cut off waits for the next time.
    @Test func noRemovalStartsWhileAnotherSwitchesPushOff() async throws {
        var anna = ""
        var bo = ""
        let world = try await MailWorld.make(prepare: { $0.push.support = PushSupport(askPermission: { true }, registerForRemote: {}) }) {
            mail in
            anna = await mail.addAccount("anna@example.org")
            bo = await mail.addAccount("bo@example.org")
            let id = bo
            await mail.changeAccounts { $0.cutRemovals.insert(id) }
        }
        try? await world.app.settings.removeAccount(bo)
        await world.mail.hold("push.disable")
        let removing = Task { try await world.app.settings.removeAccount(anna) }
        try await world.mail.whenHeld("push.disable")
        await world.app.settings.finishRemovals()
        #expect(await world.commands("accounts.remove").map { $0.params["id"] } == [bo])
        await world.mail.release("push.disable")
        try await removing.value
    }

    @Test func removingAnAccountGoesOnWhenPushCannotBeSwitchedOff() async throws {
        var anna = ""
        let world = try await MailWorld.make(prepare: { $0.push.support = PushSupport(askPermission: { true }, registerForRemote: {}) }) {
            mail in
            anna = await mail.addAccount("anna@example.org")
            await mail.fail("push.disable", code: "push_refused")
        }
        try await world.app.settings.removeAccount(anna)
        #expect(await world.commands("accounts.remove").map { $0.params["id"] } == [anna])
        #expect(world.app.engineAccounts.isEmpty)
    }

    /// What removing would lose is never taken as nothing when it cannot be read.
    @Test func unsentWorkThatCannotBeReadIsNotNone() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in anna = await mail.addAccount("anna@example.org") }
        for command in ["mail.pending", "calendar.pending", "contacts.pending"] {
            await world.mail.fail(command)
            #expect(await world.app.settings.unsentWork(of: anna) == nil)
            await world.mail.succeed(command)
        }
        #expect(await world.app.settings.unsentWork(of: anna) == UnsentWork(changes: 0, messages: 0))
    }

    /// The engine's changes waiting for the server are what removing the account would lose.
    @Test func removingAnAccountTellsWhatWouldBeLost() async throws {
        var anna = ""
        var bo = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            bo = await mail.addAccount("bo@example.org")
        }
        #expect(await world.app.settings.unsentWork(of: anna) == UnsentWork(changes: 0, messages: 0))
        await world.mail.addPending(anna, kind: "setFlagged", message: "m1")
        await world.mail.addPending(anna, kind: "send", message: "m2")
        let id = anna
        await world.mail.changeCalendar { $0.pending[id] = 1 }
        #expect(await world.app.settings.unsentWork(of: anna) == UnsentWork(changes: 2, messages: 1))
        #expect(await world.app.settings.unsentWork(of: bo) == UnsentWork(changes: 0, messages: 0))
    }

    @Test func defaultCalendarIsSaved() async throws {
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            await mail.changeCalendar { calendar in
                calendar.addCalendar("Work", account: anna, isDefault: true)
                calendar.addCalendar("Family", account: anna)
            }
        }
        let family = try #require(await world.mail.calendar.calendars.first { $0["name"]?.string == "Family" }?["id"]?.string)
        try await world.app.settings.setDefaultCalendar(family)
        let rows = try await world.app.client.calendars()
        #expect(rows.filter(\.isDefault).map(\.id) == [family])
    }
}

/// The CalDAV and CardDAV addresses and switches, on the engine (`accounts.set`,
/// `accounts.dav_confirm`, the `caldav.<account>` and `carddav.<account>` settings).
@MainActor @Suite struct AccountDAVSettingsTests {
    private func world(_ change: @escaping @Sendable (inout FakeAccounts.Account) -> Void) async throws
        -> (MailWorld, String) {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { $0.change(id, change) }
        }
        await world.app.reloadAccountDetails()
        return (world, anna)
    }

    @Test func confirmingAParkedAddressUsesIt() async throws {
        let (world, anna) = try await world { $0.cardDAVWaiting = "https://dav.elsewhere.example/" }
        #expect(world.app.attention(for: anna).map(\.id) == ["dav.contactsHost"])
        try await world.app.settings.answerDAVAddress(.contacts, yes: true, for: anna)
        let confirm = try #require(await world.commands("accounts.dav_confirm").first)
        #expect(confirm.params == ["account": anna, "kind": "contacts", "yes": "yes"])
        #expect(world.app.accountDetails[anna]?.contacts.address == "https://dav.elsewhere.example/")
        #expect(world.app.attention(for: anna).isEmpty)
    }

    @Test func decliningAParkedCalendarAddressTurnsItOff() async throws {
        let (world, anna) = try await world { $0.calDAVWaiting = "https://cal.elsewhere.example/" }
        #expect(world.app.attention(for: anna).map(\.id) == ["dav.calendarHost"])
        try await world.app.settings.answerDAVAddress(.calendars, yes: false, for: anna)
        #expect(await world.commands("accounts.dav_confirm").first?.params["yes"] == "no")
        #expect(world.app.accountDetails[anna]?.calendars.isOff == true)
        #expect(world.app.attention(for: anna).isEmpty)
    }

    @Test func aTypedAddressGoesToTheEngineTrimmed() async throws {
        let (world, anna) = try await world { $0.calDAV = "https://dav.example.org/cal/" }
        try await world.app.settings.setDAVAddresses(calDAV: "  https://dav.example.org/other/ ", cardDAV: nil, for: anna)
        let set = try #require(await world.commands("accounts.set").first)
        #expect(set.params == ["account": anna, "caldav": "https://dav.example.org/other/"])
        #expect(world.app.accountDetails[anna]?.calendars.address == "https://dav.example.org/other/")
    }

    /// The engine's refusals are said as the screens say them: a sign-in the servers refused, a
    /// server out of reach, anything else not saved.
    @Test func theEnginesRefusalsAreSaidAsTheScreensSayThem() async throws {
        let (world, anna) = try await world { _ in }
        await #expect(throws: AccountSettingsError.refused) {
            try await world.app.settings.changePassword("wrong", for: anna)
        }
        await world.mail.changeAccounts { $0.failing["accounts.set"] = "server_failed" }
        await #expect(throws: AccountSettingsError.unreachable) {
            try await world.app.settings.updateAccount(anna, AccountNames(name: "Work"))
        }
        await world.mail.changeAccounts { $0.failing["accounts.set"] = "not_found" }
        await #expect(throws: AccountSettingsError.notSaved) {
            try await world.app.settings.setDAVAddresses(calDAV: "https://dav.example.org/", cardDAV: nil, for: anna)
        }
    }

    @Test func anAddressTheEngineRefusesIsNotSaved() async throws {
        let (world, anna) = try await world { _ in }
        await #expect(throws: AccountSettingsError.notSaved) {
            try await world.app.settings.setDAVAddresses(calDAV: nil, cardDAV: "http://dav.example.org/", for: anna)
        }
    }

    /// Off is the setting; on is the setting, then the addresses looked for again.
    @Test func theSwitchesAreTheEnginesSettings() async throws {
        let (world, anna) = try await world { _ in }
        try await world.app.settings.setDAVOn(.calendars, false, for: anna)
        try await world.app.settings.setDAVOn(.contacts, true, for: anna)
        let sets = await world.engine.settingsRequests.filter {
            $0["operation"]?.string == "settings.set" && $0["key"]?.string != "default_signature"
        }
        #expect(sets.map { $0["key"]?.string } == ["caldav.\(anna)", "carddav.\(anna)"])
        #expect(sets.map { $0["value"]?.bool } == [false, true])
        #expect(await world.commands("accounts.dav_lookup").map { $0.params["account"] } == [anna])
    }

    @Test func turningASideOffCountsItsUnsentChanges() async throws {
        let (world, anna) = try await world { _ in }
        await world.mail.changeCalendar { $0.pending[anna] = 3 }
        #expect(await world.app.settings.unsentChanges(.calendars, of: anna) == 3)
        #expect(await world.app.settings.unsentChanges(.contacts, of: anna) == 0)
    }

    @Test func aRefreshOfOneSideIsThatSideOfThatAccount() async throws {
        let (world, anna) = try await world { _ in }
        await world.app.settings.refreshDAV(.contacts, of: anna)
        let refresh = try #require(await world.commands("sync.refresh").last)
        #expect(refresh.params == ["area": "contacts", "account": anna])
    }
}
