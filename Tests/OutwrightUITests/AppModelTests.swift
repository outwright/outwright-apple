// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

@MainActor @Suite struct AppModelTests {
    private func newApp() throws -> AppModel {
        AppModel()
    }

    @Test func aResultOpensBesideSearchInTheColumns() throws {
        let app = try newApp()
        app.searchInColumns = true
        app.isSearching = true
        app.openSearchResult("m4")
        #expect(app.searchSelection == "m4")
        #expect(app.isSearching)
        #expect(app.messageToOpen == nil)
    }

    @Test func aResultClosesTheCoverOnAPhone() throws {
        let app = try newApp()
        app.isSearching = true
        app.openSearchResult("m4")
        #expect(!app.isSearching)
        #expect(app.messageToOpen == "m4")
    }

    @Test func searchMovesToTheCoverWhenTheWindowNarrows() throws {
        let app = try newApp()
        app.searchInColumns = true
        app.searchText = "invoice"
        app.isSearching = true
        app.openSearchResult("m4")
        app.searchInColumns = false
        #expect(app.isSearching)
        #expect(app.searchText == "invoice")
        #expect(app.searchSelection == nil)
        #expect(app.messageToOpen == "m4")
    }

    @Test func searchingFromAnotherTabOpensItInMail() throws {
        let app = try newApp()
        app.searchInColumns = true
        app.selectedTab = .calendar
        app.startSearch()
        #expect(app.selectedTab == .mail)
        #expect(app.isSearching)
    }

    @Test func searchKeepsItsModelAcrossAResize() throws {
        let app = try newApp()
        app.searchInColumns = true
        app.startSearch()
        let model = try #require(app.search)
        app.searchInColumns = false
        #expect(app.search === model)
    }

    @Test func closingSearchLetsItsModelGo() throws {
        let app = try newApp()
        app.startSearch()
        app.isSearching = false
        #expect(app.search == nil)
    }

    @Test func searchStartsWithTheLaunchQuery() throws {
        let app = try newApp()
        app.searchText = "invoice"
        app.isSearching = true
        #expect(app.search?.query == "invoice")
    }

    @Test func aFolderChosenDuringSearchInTheColumnsShowsTheFolder() throws {
        let app = try newApp()
        app.searchInColumns = true
        app.startSearch()
        app.open("f3")
        #expect(!app.isSearching)
        #expect(app.scope == .folder("f3"))
    }

    @Test func aMessageOpenedFromElsewhereEndsSearchInTheColumns() throws {
        let app = try newApp()
        app.searchInColumns = true
        app.startSearch()
        app.messageToOpen = "m4"
        #expect(!app.isSearching)
        #expect(app.messageToOpen == "m4")
    }

    @Test func choosingTheSameFolderAgainIsStillAChoice() throws {
        let app = try newApp()
        app.open("f3")
        let before = app.foldersChosen
        app.open("f3")
        #expect(app.foldersChosen != before)
    }

    @Test func anEventFromSearchInTheColumnsOpensOverIt() throws {
        let app = try newApp()
        app.searchInColumns = true
        app.isSearching = true
        let request = EventRequest(event: "e1", occurrence: nil)
        app.pendingEvent = request
        app.searchHandedOver()
        #expect(app.eventToShow == request)
        #expect(app.isSearching)
    }

    @Test func anEventFromTheSearchCoverWaitsForItToClose() throws {
        let app = try newApp()
        app.isSearching = true
        app.pendingEvent = EventRequest(event: "e1", occurrence: nil)
        app.searchHandedOver()
        #expect(!app.isSearching)
        #expect(app.eventToShow == nil)
    }

    /// The first start, with no account: adding one is what comes up (#58), once the engine has said so.
    @Test func withNoAccountTheAppOpensAddAccount() async throws {
        let world = try await MailWorld.make()
        world.app.appeared()
        #expect(world.app.isAddingAccount)
    }

    /// Before the engine answers, no account is not known: Add account waits for its answer.
    @Test func addAccountWaitsForTheEnginesAnswer() async throws {
        let mail = FakeMailEngine()
        let engine = ScriptedEngine(mail.script)
        let app = AppModel(client: AppModel.engineClient(engine), host: FakeEngineHost())
        app.appeared()
        #expect(!app.isAddingAccount)
        await app.startEngine()
        #expect(app.isAddingAccount)
    }

    /// Cancelling the first run's Add account would leave no way in, so it is told apart from the plus.
    @Test func theFirstAccountIsAddedFromAScreenThatCannotBeLeft() async throws {
        let world = try await MailWorld.make()
        let app = world.app
        app.appeared()
        #expect(app.addingFirstAccount)
        app.isAddingAccount = false
        await world.mail.addAccount("anna@example.org")
        await app.reloadEngineAccounts()
        app.isAddingAccount = true
        #expect(!app.addingFirstAccount)
    }

    /// The empty list says the mail is on its way until the account's first sync has ended.
    @Test func anAccountIsInItsFirstSyncUntilItsSyncEnds() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { $0.change(id) { $0.state = nil } }
        }
        #expect(world.app.isFirstSync(anna))
        await world.engine.broadcast("sync", .object(["account": .string(anna), "state": .string("syncing"), "pending": .number(0)]))
        try await waitUntil { world.app.engineAccounts.first?.sync.state == .syncing }
        #expect(world.app.isFirstSync(anna))
        await world.engine.broadcast("sync", .object(["account": .string(anna), "state": .string("synced"), "pending": .number(0)]))
        try await waitUntil { !world.app.isFirstSync(anna) }
        #expect(!world.app.isFirstSync(anna))
        // A later sync is no first one.
        await world.engine.broadcast("sync", .object(["account": .string(anna), "state": .string("syncing"), "pending": .number(0)]))
        try await waitUntil { world.app.engineAccounts.first?.sync.state == .syncing }
        #expect(!world.app.isFirstSync(anna))
    }

    /// An account whose sync the engine told ended before is never in its first sync.
    @Test func anAccountTheEngineHasSyncedIsNotInItsFirstSync() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        let anna = try #require(world.app.engineAccounts.first?.id)
        #expect(!world.app.isFirstSync(anna))
        #expect(!world.app.isFirstSync("no-such-account"))
    }

    @Test func withAnAccountTheAppOpensNothing() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        world.app.appeared()
        #expect(!world.app.isAddingAccount)
    }

    // Accounts that could not be read are not "no account" (review of #58).
    @Test func unreadableAccountsDoNotOpenAddAccount() async throws {
        let world = try await MailWorld.make { mail in await mail.fail("accounts.list") }
        world.app.appeared()
        #expect(!world.app.isAddingAccount)
    }

    @Test func openingAFolderFromAnotherTabGoesToMail() throws {
        let app = try newApp()
        app.selectedTab = .calendar
        app.open("f1")
        #expect(app.selectedTab == .mail)
        app.selectedTab = .contacts
        app.openAllInboxes()
        #expect(app.selectedTab == .mail)
    }

    @Test func anEventFromAReminderClosesTheDrawer() throws {
        let app = AppModel()
        app.isDrawerOpen = true
        app.showEvent(EventRequest(event: "e1", occurrence: nil))
        #expect(!app.isDrawerOpen)
    }

    /// The drawer and its sheet leave together, so the sheet's own dismissal may never be called.
    @Test func aDrawerSheetGoneWithTheDrawerStillLetsTheEventShow() throws {
        let app = AppModel()
        app.isDrawerOpen = true
        app.localSheet(UUID(), isOpen: true, inDrawer: true)
        app.showEvent(EventRequest(event: "e1", occurrence: nil))
        #expect(app.eventToShow == nil)
        app.drawerClosed()
        #expect(app.eventToShow != nil)
    }

    @Test func gearOpensSettingsAtTheSelectedAccount() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        let app = world.app
        let anna = try #require(app.engineAccounts.first?.id)
        app.showSettings(account: anna)
        #expect(app.isShowingSettings && app.settingsAccount == anna)
        app.isShowingSettings = false
        app.showSettings(account: nil)
        #expect(app.isShowingSettings && app.settingsAccount == nil)
    }

    @Test func draftsOpensTheDraftsOfTheAccountInView() async throws {
        let world = try await MailWorld.make { mail in
            await mail.addAccount("anna@example.org")
            await mail.addAccount("bo@example.org")
        }
        let app = world.app
        let (annaID, boID) = (try #require(app.engineAccounts.first?.id), try #require(app.engineAccounts.last?.id))
        app.openDrafts()
        #expect(app.scope == .folder(await world.mail.folder(annaID, .drafts)))
        app.scope = .folder(await world.mail.folder(boID, .inbox))
        app.openDrafts()
        #expect(app.scope == .folder(await world.mail.folder(boID, .drafts)))
    }

    @Test func closingDraftsReturnsToWhereTheOwnerWas() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        let app = world.app
        let id = try #require(app.engineAccounts.first?.id)
        #expect(!app.isInDrafts)
        app.openDrafts()
        #expect(app.isInDrafts)
        app.closeDrafts()
        #expect(app.scope == .allAccounts, "back to every account's Inbox, where Drafts was opened from")
        let sent = await world.mail.folder(id, .sent)
        app.open(sent)
        app.openDrafts()
        app.closeDrafts()
        #expect(app.scope == .folder(sent))
    }

    @Test func closingDraftsOpenedFromTheDrawerGoesToTheAccountsInbox() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        let app = world.app
        let id = try #require(app.engineAccounts.first?.id)
        app.open(await world.mail.folder(id, .drafts))
        #expect(app.isInDrafts)
        app.closeDrafts()
        #expect(app.scope == .folder(await world.mail.folder(id, .inbox)))
    }

    @Test func choosingAFolderClosesTheDrawer() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        let app = world.app
        let id = try #require(app.engineAccounts.first?.id)
        app.isDrawerOpen = true
        let sent = await world.mail.folder(id, .sent)
        app.open(sent)
        #expect(app.scope == .folder(sent))
        #expect(!app.isDrawerOpen)
        #expect(app.engineAccountInView?.id == id)
    }

    @Test func composeRequestsCarryTheirKind() throws {
        let app = AppModel()
        app.compose(.reply("m4"))
        #expect(app.composeRequest?.kind == .reply("m4"))
    }

    @Test func syncFailuresAreShownByAccountAndKind() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { $0.note(id, area: "mail", code: "no_password", retryable: false) }
        }
        await world.app.refresh()
        #expect(world.app.syncProblems.map(\.account) == [anna])
        #expect(world.app.syncProblems.map(\.problem) == [.noPassword])
    }

    @Test func aTappedSyncProblemOpensItsAccountsSettings() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { $0.note(id, area: "mail", code: "imap.net.timeout") }
        }
        let app = world.app
        await app.refresh()
        let problem = try #require(app.attention.first)
        app.act(on: problem)
        #expect(app.isShowingSettings)
        #expect(app.settingsAccount == anna)
        app.isShowingSettings = false
        app.showSettings()
        #expect(app.isShowingSettings)
        #expect(app.settingsAccount == nil)
    }

    @Test func aTappedProblemOfARemovedAccountOpensTheList() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        world.app.act(on: AttentionItem(AccountProblem(account: "gone", problem: .unreachable)))
        #expect(world.app.isShowingSettings)
        #expect(world.app.settingsAccount == nil)
    }

    /// A send refused for good is back in Drafts; one to be tried again is what its code says.
    @Test func aMessageRefusedForGoodIsANotSentProblem() {
        func entry(_ code: String, retryable: Bool) -> JournalEntry {
            JournalEntry(time: "2026-11-22T08:00:00Z", account: "a", area: "send", code: code, isRetryable: retryable)
        }
        #expect(SyncProblem(send: entry("smtp.recipient_rejected.550", retryable: false)) == .notSent)
        #expect(SyncProblem(send: entry("send.protection_key_missing", retryable: false)) == .notSent)
        #expect(SyncProblem(send: entry("smtp.recipient_rejected.450", retryable: true)) == .server)
        #expect(SyncProblem(send: entry("smtp.net", retryable: true)) == .unreachable)
        #expect(SyncProblem(send: entry("", retryable: false)) == nil)
    }

    /// An account as `accounts.list` gives it, with what the engine says needs attention.
    private func account(
        _ attention: [EngineAttention], area: String = "", code: String = "", state: EngineSyncState = .synced
    ) -> EngineAccount {
        EngineAccount(
            id: "a", name: "Anna", address: "anna@example.org", provider: "microsoft",
            sync: AccountSync(state: state, pending: 0, area: area, code: code), attention: attention)
    }

    /// A mailbox its organization blocks is said as such, even after a send it refused is back in
    /// Drafts: no later send goes through to clear that.
    @Test func aBlockedMailboxOutranksARefusedSend() {
        let blocked = account([
            EngineAttention(id: "mail.failed", code: "graph.mail_blocked"),
            EngineAttention(id: "send.failed", code: "graph.mail_blocked")
        ])
        #expect(AppModel.problem(blocked) == .mailBlocked)
        #expect(AppModel.problem(account([EngineAttention(id: "send.failed", code: "graph.forbidden")])) == .notSent)
    }

    /// A send to be tried again is said only while the engine says one waits in the queue (#148);
    /// one refused for good is back in Drafts, whatever waits.
    @Test func aSendToBeTriedAgainIsAProblemOnlyWhileItWaits() {
        #expect(AppModel.problem(account([])) == nil, "nothing waits: the engine says nothing")
        let waiting = EngineAttention(id: "send.failed", code: "graph.mail_blocked", retryable: true)
        #expect(AppModel.problem(account([waiting])) == .mailBlocked)
        #expect(AppModel.problem(account([EngineAttention(id: "send.failed", code: "graph.forbidden")])) == .notSent)
    }

    /// Contacts or a calendar failing while mail works are the account's problem (#163); a mail
    /// problem comes first, and a lost sign-in before everything.
    @Test func contactsOrACalendarThatFailAreTheAccountsProblem() {
        #expect(AppModel.problem(account([], area: "contacts", code: "dav.status.400")) == .contacts)
        #expect(AppModel.problem(account([], area: "calendar", code: "dav.net")) == .calendar)
        #expect(AppModel.problem(account([])) == nil)
        let mailDown = [EngineAttention(id: "mail.failed", code: "imap.net.closed", retryable: true)]
        #expect(AppModel.problem(account(mailDown, area: "contacts", code: "dav.status.400")) == .unreachable)
        #expect(AppModel.problem(account(mailDown, state: .signInNeeded)) == .signInAgain)
        #expect(AppModel.problem(account([EngineAttention(id: "openpgp.unpublished")])) == nil, "a module's item")
    }

    @Test func aComposeSheetThatGoesWithAnUnkeptDraftIsSaidWithoutHoldingWhatWaits() async throws {
        let app = AppModel()
        let rig = try await ComposeRig.make { await $0.failWrites(["no_folder"]) }
        let model = try await rig.model()
        model.subject = "Kept?"
        app.composeRequest = ComposeRequest(kind: .new)
        app.pendingPerson = PersonRequest(address: MailAddress(email: "bo@example.org"))
        app.composeRequest = nil
        // The sheet's dismiss and its disappearance come in either order.
        app.openPending()
        app.composeGone(model)
        try await waitUntil { app.draftNotKept != nil }
        #expect(app.draftNotKept == .noDraftsFolder)
        #expect(app.personToShow != nil, "a banner, not a sheet: what waited opens all the same")
        app.pendingCompose = ComposeRequest(kind: .new)
        app.openPending()
        #expect(app.composeRequest != nil, "and nothing waits behind it")
        #expect(app.draftNotKept == .noDraftsFolder, "the banner stays until the owner clears it")
    }

    @Test func aComposeSheetThatGoesAfterSendSaysNothing() async throws {
        let app = AppModel()
        let rig = try await ComposeRig.make { await $0.failWrites(["no_folder"]) }
        let model = try await rig.model()
        model.subject = "Gone"
        model.discard()
        await app.composeGone(model).value
        #expect(app.draftNotKept == nil)
        #expect(await rig.writes().isEmpty)
    }

    @Test func composeAskedForWhileComposeIsOpenWaitsForIt() throws {
        let app = AppModel()
        app.compose(.new)
        let first = app.composeRequest
        app.compose(.to(OutwrightClient.MailAddress(name: nil, email: "bo@example.org")))
        #expect(app.composeRequest == first, "the open message is not swapped away")
        app.composeRequest = nil
        app.openPending()
        #expect(app.composeRequest?.kind == .to(OutwrightClient.MailAddress(name: nil, email: "bo@example.org")))
    }

    /// After Send a toast says the message is going, and goes once the account's mail has been
    /// brought in step (which sends it).
    @Test func theSendingToastGoesOnceTheSendIsTried() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        let id = try #require(world.app.engineAccounts.first?.id)
        await world.app.sent(from: id)
        #expect(world.app.sending == nil)
        #expect(await world.commands("sync.refresh").last?.params == ["area": "mail", "account": id])
    }
}
