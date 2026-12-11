// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Testing

@testable import OutwrightUI

/// A module that reports what it is given.
@MainActor private final class FakeAttention: AccountAttention {
    var reports: [AttentionItem] = []
    var putRight: (@MainActor ((AttentionItem) -> Bool) -> Void)?
    func items(for accounts: [EngineAccount]) async -> [AttentionItem] { reports }
    func revisions(_ putRight: @escaping @MainActor ((AttentionItem) -> Bool) -> Void) { self.putRight = putRight }
    /// Explains only its own items.
    func explanation(of item: AttentionItem) -> AnyView? {
        item.id.hasPrefix("module.") ? AnyView(Text(verbatim: "Why")) : nil
    }
}

/// A module whose first report waits until released, and says "old"; every later one says "new" at once.
@MainActor private final class GatedAttention: AccountAttention {
    let account: String
    var calls = 0
    var putRight: (@MainActor ((AttentionItem) -> Bool) -> Void)?
    private var gate: CheckedContinuation<Void, Never>?
    init(account: String) { self.account = account }
    func revisions(_ putRight: @escaping @MainActor ((AttentionItem) -> Bool) -> Void) { self.putRight = putRight }
    func items(for accounts: [EngineAccount]) async -> [AttentionItem] {
        calls += 1
        guard calls == 1 else {
            return [AttentionItem(id: "new", account: account, text: "", action: .accountSettings)]
        }
        await withCheckedContinuation { gate = $0 }
        return [AttentionItem(id: "old", account: account, text: "", action: .accountSettings)]
    }
    func release() {
        gate?.resume()
        gate = nil
    }
}

/// A provider of the build, signing in in the browser, or with an app password.
@MainActor final class FakeProvider: AccountProvider {
    let id: String
    let addTitle: String
    let addNote: String? = nil
    let addIdentifier: String
    let signInHeader = "Sign in"
    let signIn: ProviderSignIn

    init(_ id: String, signIn: ProviderSignIn = .browser) {
        self.id = id
        addTitle = id
        addIdentifier = "addAccount.\(id)"
        self.signIn = signIn
    }
}

@MainActor @Suite struct AccountAttentionTests {
    private func item(_ id: String, _ account: String) -> AttentionItem {
        AttentionItem(id: id, account: account, text: "Something", action: .accountSettings)
    }

    private func world(_ addresses: [String] = ["anna@example.org", "bert@example.org"]) async throws
        -> (MailWorld, [String]) {
        var ids: [String] = []
        let world = try await MailWorld.make { mail in
            for address in addresses { ids.append(await mail.addAccount(address)) }
        }
        return (world, ids)
    }

    /// "A message wasn't sent" goes to that account's Drafts, not to settings.
    @Test func notSentProblemOpensDrafts() async throws {
        let (world, ids) = try await world()
        let app = world.app
        app.selectedTab = .contacts
        let item = AttentionItem(AccountProblem(account: ids[1], problem: .notSent))
        #expect(item.action == .drafts)
        app.act(on: item)
        #expect(app.scope == .folder(await world.mail.folder(ids[1], .drafts)))
        #expect(app.selectedTab == .mail)
        #expect(!app.isShowingSettings)
    }

    /// A send the server refused for good (the journal's send entry, not to be tried again) is the
    /// account's banner, leading to its Drafts; a later send that went through takes it away.
    @Test func aRefusedSendIsTheAccountsBannerUntilASendGoesThrough() async throws {
        let (world, ids) = try await world()
        await world.mail.changeAccounts { $0.note(ids[0], area: "send", code: "smtp.rejected.554", retryable: false) }
        await world.app.updateAttention()
        let banner = try #require(world.app.attention(for: ids[0]).first)
        #expect(banner.id == AttentionItem.id(for: .notSent))
        #expect(banner.action == .drafts)
        #expect(world.app.attention(for: ids[1]).isEmpty)
        await world.mail.changeAccounts { $0.note(ids[0], area: "send") }
        await world.app.updateAttention()
        #expect(world.app.attention(for: ids[0]).isEmpty)
    }

    /// A send to be tried again is the account's banner only while a send of it that was tried
    /// waits in the queue (#148): another account's, or one not tried yet, doesn't keep it.
    @Test func aSendToBeTriedAgainIsTheBannerOnlyWhileItWaits() async throws {
        let (world, ids) = try await world()
        await world.mail.changeAccounts { $0.note(ids[0], area: "send", code: "graph.mail_blocked", retryable: true) }
        await world.app.updateAttention()
        #expect(world.app.syncProblems.isEmpty, "the send left the queue")
        await world.mail.addPending(ids[1], kind: "send", attempts: 1)
        await world.mail.addPending(ids[0], kind: "send")
        await world.mail.addPending(ids[0], kind: "move", attempts: 1)
        await world.app.updateAttention()
        #expect(world.app.syncProblems.isEmpty, "only another account's send, or one not tried, waits")
        await world.mail.addPending(ids[0], kind: "send", attempts: 1)
        await world.app.updateAttention()
        #expect(world.app.syncProblems == [AccountProblem(account: ids[0], problem: .mailBlocked)])
    }

    /// Contacts or a calendar the engine says are failing are the account's banner while its mail
    /// works (#163), and the banner goes once they sync again or are turned off.
    @Test func failingContactsOrACalendarAreTheAccountsBanner() async throws {
        let (world, ids) = try await world()
        await world.mail.changeAccounts { accounts in
            accounts.change(ids[0]) { $0.failingArea = "contacts"; $0.failingCode = "dav.status.400" }
            accounts.change(ids[1]) { $0.failingArea = "calendar"; $0.failingCode = "dav.net" }
        }
        await world.app.updateAttention()
        #expect(
            world.app.syncProblems == [
                AccountProblem(account: ids[0], problem: .contacts), AccountProblem(account: ids[1], problem: .calendar)
            ])
        await world.mail.changeAccounts { accounts in
            accounts.change(ids[0]) { $0.failingArea = ""; $0.failingCode = "" }
            accounts.change(ids[1]) { $0.failingArea = ""; $0.failingCode = "" }
        }
        await world.app.updateAttention()
        #expect(world.app.syncProblems.isEmpty)
    }

    /// The journal's newest mail sync of an account says what is wrong with it, by its code.
    @Test func theNewestMailSyncNamesTheProblem() async throws {
        let (world, ids) = try await world()
        await world.mail.changeAccounts { accounts in
            accounts.note(ids[0], area: "mail")
            accounts.note(ids[0], area: "mail", code: "imap.authentication_failed", retryable: true)
            accounts.note(ids[1], area: "mail", code: "imap.net.timeout")
            accounts.note(ids[1], area: "mail")
        }
        await world.app.updateAttention()
        #expect(world.app.syncProblems == [AccountProblem(account: ids[0], problem: .signIn)])
        #expect(world.app.asksForPassword(ids[0]))
        #expect(!world.app.asksForPassword(ids[1]))
    }

    /// An organization that blocks the app's mail is a problem of its own: neither a server's
    /// refusal nor a sign-in to do again.
    @Test func testMailBlockedIsItsOwnProblem() {
        #expect(SyncProblem(code: "graph.mail_blocked") == .mailBlocked)
        #expect(SyncProblem(code: "graph.unauthorized") == .signIn)
    }

    @Test func codesNameTheOwnersProblems() {
        #expect(SyncProblem(code: "") == nil)
        #expect(SyncProblem(code: "no_password") == .noPassword)
        #expect(SyncProblem(code: "needs_sign_in") == .signInAgain)
        #expect(SyncProblem(code: "smtp.authentication_failed.535") == .signIn)
        #expect(SyncProblem(code: "imap.starttls_not_offered") == .encryption)
        #expect(SyncProblem(code: "imap.net.closed") == .unreachable)
        #expect(SyncProblem(code: "graph.net") == .unreachable)
        #expect(SyncProblem(code: "secrets") == .keychain)
        #expect(SyncProblem(code: "store.no_such_folder") == .storage)
        #expect(SyncProblem(code: "imap.no") == .server)
    }

    /// An account the engine says must sign in again does, whatever the journal says.
    @Test func aSignInGoneIsSignInAgain() async throws {
        let (world, ids) = try await world(["anna@example.org"])
        await world.mail.changeAccounts { $0.change(ids[0]) { $0.state = "sign_in_needed" } }
        await world.app.reloadEngineAccounts()
        await world.app.updateAttention()
        #expect(world.app.attention(for: ids[0]).map(\.action) == [.signInAgain])
    }

    /// Every other sync problem opens the account's settings; a lost sign-in signs in again.
    @Test func syncProblemsChooseTheirAction() {
        #expect(AttentionItem(AccountProblem(account: "a", problem: .signInAgain)).action == .signInAgain)
        #expect(AttentionItem(AccountProblem(account: "a", problem: .unreachable)).action == .accountSettings)
        #expect(AttentionItem(AccountProblem(account: "a", problem: .noPassword)).action == .accountSettings)
    }

    @Test func anAccountSettingsItemOpensThatAccount() async throws {
        let (world, ids) = try await world()
        world.app.act(on: item("x", ids[0]))
        #expect(world.app.isShowingSettings)
        #expect(world.app.settingsAccount == ids[0])
    }

    /// An item about one of the account's extra addresses opens that address's page; settings opened
    /// at the account afterwards opens the account's own.
    @Test func anAddressItemOpensThatAddress() async throws {
        let (world, ids) = try await world()
        let item = AttentionItem(
            id: "x", account: ids[0], address: "support@example.org", text: "Something", action: .accountSettings)
        world.app.act(on: item)
        #expect(world.app.isShowingSettings)
        #expect(world.app.settingsAccount == ids[0])
        #expect(world.app.settingsAddress == "support@example.org")
        world.app.showSettings(account: ids[0])
        #expect(world.app.settingsAddress == nil)
    }

    /// An item that explains itself opens its module's page where it was tapped, never settings; an
    /// item no module explains has no page.
    @Test func anExplainedItemHasItsModulesPageAndLeavesSettingsShut() async throws {
        let (world, ids) = try await world()
        world.app.modules.attention = [FakeAttention()]
        let explained = AttentionItem(id: "module.thing", account: ids[0], text: "Something", action: .explain)
        world.app.act(on: explained)
        #expect(!world.app.isShowingSettings)
        #expect(world.app.explanation(of: explained) != nil)
        #expect(world.app.explanation(of: item("other.thing", ids[0])) == nil)
    }

    @Test func moduleItemsJoinSyncProblems() async throws {
        let (world, ids) = try await world()
        await world.mail.changeAccounts { $0.note(ids[0], area: "mail", code: "no_password") }
        let module = FakeAttention()
        module.reports = [item("module.thing", ids[0])]
        world.app.modules.attention = [module]
        await world.app.refresh()
        #expect(world.app.attention.contains { $0.id == "module.thing" && $0.account == ids[0] })
        #expect(world.app.attention.contains { $0.account == ids[0] && $0.id == AttentionItem.id(for: .noPassword) })
    }

    @Test func attentionForAllAccountsIsTheUnion() async throws {
        let (world, ids) = try await world()
        let module = FakeAttention()
        module.reports = [item("module.a", ids[0]), item("module.b", ids[1])]
        world.app.modules.attention = [module]
        await world.app.updateAttention()
        let app = world.app
        #expect(Set(app.attention(for: nil).map(\.id)).isSuperset(of: ["module.a", "module.b"]))
        #expect(app.attention(for: ids[0]).allSatisfy { $0.account == ids[0] })
        #expect(app.attention(for: ids[0]).contains { $0.id == "module.a" })
        #expect(!app.attention(for: ids[0]).contains { $0.id == "module.b" })
    }

    /// Mail shows the problems of the account whose folder is in view; Calendar and Contacts are of
    /// every account, so they show every account's.
    @Test func onlyMailNarrowsTheAttentionToTheAccountInView() async throws {
        let (world, ids) = try await world()
        let app = world.app
        let module = FakeAttention()
        module.reports = [item("module.a", ids[0]), item("module.b", ids[1])]
        app.modules.attention = [module]
        await app.updateAttention()
        app.scope = .folder(await world.mail.folder(ids[0], .inbox))
        app.selectedTab = .mail
        #expect(Set(app.attentionInView.map(\.account)) == [ids[0]])
        for tab in [Tab.calendar, .contacts] {
            app.selectedTab = tab
            #expect(Set(app.attentionInView.map(\.account)) == Set(ids))
        }
    }

    /// A module that learns, without a look, that an item is put right (a page of its own checked
    /// again): the item goes at once, and the others stay.
    @Test func anItemPutRightGoesAtOnce() async throws {
        let (world, ids) = try await world()
        let module = FakeAttention()
        module.reports = [item("module.a", ids[0]), item("module.b", ids[0])]
        world.app.modules.attention = [module]
        await world.app.updateAttention()
        module.putRight? { $0.id == "module.a" }
        #expect(!world.app.attention.contains { $0.id == "module.a" })
        #expect(world.app.attention.contains { $0.id == "module.b" })
    }

    /// An item put right while the module's report runs is not brought back by that report, begun
    /// before: the module reports once more after it.
    @Test func anItemPutRightDuringAReportIsReportedAgain() async throws {
        let (world, ids) = try await world(["anna@example.org"])
        await world.app.settleAttention()
        let module = GatedAttention(account: ids[0])
        world.app.modules.attention = [module]
        world.app.lookAgainAtAttention()
        try await waitUntil { module.calls == 1 }
        module.putRight? { _ in true }
        module.release()
        await world.app.settleAttention()
        #expect(module.calls == 2)
        #expect(!world.app.attention.contains { $0.id == "old" })
        #expect(world.app.attention.contains { $0.id == "new" })
    }

    @Test func itemsOfARemovedAccountAreDropped() async throws {
        let (world, ids) = try await world(["anna@example.org"])
        let module = FakeAttention()
        module.reports = [item("module.a", ids[0]), item("module.gone", "gone")]
        world.app.modules.attention = [module]
        await world.app.updateAttention()
        #expect(world.app.attention.contains { $0.id == "module.a" })
        #expect(!world.app.attention.contains { $0.account == "gone" })
    }

    /// Contacts found outside the account's domain wait for a yes or no: the account says so everywhere.
    @Test func contactsOutsideTheDomainAskForAttention() async throws {
        let (world, ids) = try await world(["anna@example.org"])
        await world.mail.changeAccounts { $0.change(ids[0]) { $0.cardDAVWaiting = "https://dav.elsewhere.example/" } }
        await world.app.updateAttention()
        let asking = world.app.attention(for: ids[0]).filter { $0.action == .accountSettings }
        #expect(asking.map(\.id) == ["dav.contactsHost"])
        try await world.app.settings.answerDAVAddress(.contacts, yes: true, for: ids[0])
        #expect(world.app.attention(for: ids[0]).isEmpty)
    }

    /// A look asked for while one runs is made after it, and what it finds stands: an answer that
    /// was on its way when the change came never stays.
    @Test func theLookAskedLaterWins() async throws {
        let (world, ids) = try await world(["anna@example.org"])
        await world.app.settleAttention()
        let module = GatedAttention(account: ids[0])
        world.app.modules.attention = [module]
        let first = Task { await world.app.updateAttention() }
        try await waitUntil { module.calls == 1 }
        let second = Task { await world.app.updateAttention() }
        // The second look has asked the module again while its first report is held.
        try await waitUntil("the module asked again") {
            world.app.attentionLooks.modules[ObjectIdentifier(module)]?.wanted != nil
        }
        module.release()
        await first.value
        await second.value
        #expect(module.calls == 2, "one look after the one under way, not one each")
        #expect(world.app.attention.contains { $0.id == "new" })
        #expect(!world.app.attention.contains { $0.id == "old" })
    }

    /// A module whose report is slow (it asks the network) never holds a sync problem back: the look
    /// shows it at once, and the module's items join when they come.
    @Test func aSlowModuleReportDoesNotHoldASyncItemBack() async throws {
        let (world, ids) = try await world(["anna@example.org"])
        await world.app.settleAttention()
        let module = GatedAttention(account: ids[0])
        world.app.modules.attention = [module]
        world.app.lookAgainAtAttention()
        try await waitUntil { module.calls == 1 }
        await world.mail.changeAccounts { $0.note(ids[0], area: "mail", code: "no_password") }
        await world.app.lookAgainAtAttention().value
        #expect(world.app.attention.contains { $0.id == AttentionItem.id(for: .noPassword) })
        #expect(!world.app.attention.contains { $0.id == "old" })
        module.release()
        await world.app.settleAttention()
        #expect(world.app.attention.contains { $0.id == "new" })
        #expect(world.app.attention.contains { $0.id == AttentionItem.id(for: .noPassword) })
    }

    /// A second tap on Sign in again while the first sign-in runs starts no other.
    @Test func aSecondSignInTapWhileOneRunsDoesNothing() async throws {
        var anna = ""
        let world = try await MailWorld.make(prepare: { $0.modules.providers = [FakeProvider("slow")] }) { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { accounts in
                accounts.change(id) {
                    $0.provider = "slow"
                    $0.auth = "oauth"
                    $0.state = "sign_in_needed"
                }
            }
            await mail.hold("accounts.signin")
        }
        let app = world.app
        let item = AttentionItem(AccountProblem(account: anna, problem: .signInAgain))
        app.act(on: item)
        #expect(app.isSigningIn(anna))
        // The second tap comes while the first sign-in is with the engine.
        try await world.mail.whenHeld("accounts.signin")
        app.act(on: item)
        await world.mail.release("accounts.signin")
        try await waitUntil { !app.isSigningIn(anna) }
        let signIns = await world.commands("accounts.signin")
        #expect(signIns.count == 1)
        #expect(signIns.first?.params == ["email": "anna@example.org", "provider": "slow"])
        #expect(!app.isSigningIn(anna))
    }
}
