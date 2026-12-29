// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightUI

/// What asks the owner for attention on an account, and how the owner puts it right: a problem the
/// last sync or send named, a sign-in again, a sign-in offered, a module's own item; the account's
/// provider and how it signs in.
@MainActor @Suite struct AccountAttentionScenarioTests {
    private func item(_ id: String, _ account: String) -> AttentionItem {
        AttentionItem(id: id, account: account, text: "Something", action: .accountSettings)
    }

    @Test(.scenario) func whatAsksForAttention() async throws {
        var (made, other, third) = ("", "", "")
        let stub = FakeProvider("stub")
        let mailer = FakeProvider("mailer", signIn: .appPassword(AppPasswordSignIn(
            fieldTitle: "App password", note: "", linkTitle: "", page: URL(string: "https://example.org/")!, refused: "No")))
        let world = try await MailWorld.make(prepare: { $0.modules.providers = [stub, mailer] }) { mail in
            made = await mail.addAccount("anna@example.org")
            other = await mail.addAccount("bert@example.org")
            third = await mail.addAccount("cy@stub.example")
            let id = third
            await mail.changeAccounts {
                $0.providers = ["stub.example": "stub"]
                $0.change(id) { $0.provider = "stub" }
            }
        }
        defer { world.close() }
        let (anna, bert, cy) = (made, other, third)
        let app = world.app

        try await step("a code names the owner's problem, by protocol and by class") {
            #expect(SyncProblem(code: "") == nil)
            #expect(SyncProblem(code: "no_password") == .noPassword)
            #expect(SyncProblem(code: "needs_sign_in") == .signInAgain)
            #expect(SyncProblem(code: "never_signed_in", failure: .signIn) == .signInFirst)
            #expect(SyncProblem(code: "no_password_yet", failure: .signIn) == .passwordFirst)
            #expect(SyncProblem(code: "graph.mail_blocked") == .mailBlocked)
            for code in ["smtp.authentication_failed.535", "jmap.auth", "dav.unauthorized", "graph.unauthorized"] {
                #expect(SyncProblem(code: code) == .signIn, "\(code)")
            }
            for code in ["imap.net.closed", "jmap.net.timeout", "graph.net"] { #expect(SyncProblem(code: code) == .unreachable) }
            for code in ["graph.throttled", "imap.unavailable", "jmap.status.429", "dav.status.503", "imap.unavailable.unavailable"] {
                #expect(SyncProblem(code: code) == .busy, "\(code)")
            }
            #expect(SyncProblem(code: "jmap.status.500") == .server && SyncProblem(code: "imap.no") == .server)
            for head in ["imap", "smtp", "jmap", "graph", "dav", "oauth"] {
                #expect(SyncProblem(code: head + ".certificate") == .certificate)
                #expect(SyncProblem(code: head + ".unknown_host") == .unknownHost)
            }
            #expect(SyncProblem(code: "imap.starttls_not_offered") == .encryption && SyncProblem(code: "imap.data_before_tls") == .insecure)
            #expect(SyncProblem(code: "secrets") == .keychain && SyncProblem(code: "store.no_such_folder") == .storage)
            #expect(SyncProblem(code: "imap.no.contactadmin", failure: .signIn) == .signIn)
            #expect(SyncProblem(code: "imap.no.contactadmin", failure: .passing) == .server)
            #expect(AttentionItem(AccountProblem(account: "a", problem: .signInAgain)).action == .signInAgain)
            #expect(AttentionItem(AccountProblem(account: "a", problem: .unreachable)).action == .accountSettings)
            #expect(AttentionItem(AccountProblem(account: "a", problem: .notSent)).action == .drafts)
        }
        try await step("the newest mail sync names the problem and a sign-in problem asks for a password") {
            await world.mail.changeAccounts { accounts in
                accounts.note(anna, area: "mail")
                accounts.note(anna, area: "mail", code: "imap.authentication_failed", failure: "sign_in")
                accounts.note(bert, area: "mail", code: "imap.net.timeout")
                accounts.note(bert, area: "mail")
            }
            await app.updateAttention()
            #expect(app.syncProblems == [AccountProblem(account: anna, problem: .signIn)])
            #expect(app.asksForPassword(anna) && !app.asksForPassword(bert))
            await world.mail.changeAccounts { $0.note(anna, area: "mail") }
        }
        try await step("a refused send is the banner until a send goes through, and a send tried again only while it waits") {
            await world.mail.changeAccounts { $0.note(anna, area: "send", code: "smtp.rejected.554", failure: "refused") }
            await app.updateAttention()
            let banner = try #require(app.attention(for: anna).first)
            #expect(banner.id == AttentionItem.id(for: .notSent) && banner.action == .drafts)
            #expect(app.attention(for: bert).isEmpty)
            app.selectedTab = .contacts
            app.act(on: banner)
            #expect(app.scope == .folder(await world.mail.folder(anna, .drafts)) && app.selectedTab == .mail)
            await world.mail.changeAccounts { $0.note(anna, area: "send") }
            await app.updateAttention()
            #expect(app.attention(for: anna).isEmpty)

            await world.mail.changeAccounts { $0.note(anna, area: "send", code: "graph.mail_blocked", failure: "owner") }
            await app.updateAttention()
            #expect(app.syncProblems.isEmpty, "the send left the queue")
            await world.mail.addPending(bert, kind: "send", attempts: 1)
            await world.mail.addPending(anna, kind: "send")
            await world.mail.addPending(anna, kind: "move", attempts: 1)
            await app.updateAttention()
            #expect(app.syncProblems.isEmpty, "only another account's send, or one not tried, waits")
            await world.mail.addPending(anna, kind: "send", attempts: 1)
            await app.updateAttention()
            #expect(app.syncProblems == [AccountProblem(account: anna, problem: .mailBlocked)])
            await world.mail.changeAccounts { $0.note(anna, area: "send") }
        }
        try await step("failing contacts or a calendar are the account's banner, until they work again") {
            await world.mail.changeAccounts { accounts in
                accounts.change(anna) { $0.failingArea = "contacts"; $0.failingCode = "dav.status.400" }
                accounts.change(bert) { $0.failingArea = "calendar"; $0.failingCode = "dav.net" }
            }
            await app.updateAttention()
            let problems = app.syncProblems.filter { $0.account != anna || $0.problem != .mailBlocked }
            #expect(problems.contains(AccountProblem(account: anna, problem: .contacts)))
            #expect(problems.contains(AccountProblem(account: bert, problem: .calendar)))
            await world.mail.changeAccounts { accounts in
                accounts.change(anna) { $0.failingArea = ""; $0.failingCode = "" }
                accounts.change(bert) { $0.failingArea = ""; $0.failingCode = "" }
            }
            await app.updateAttention()
            #expect(!app.syncProblems.contains { $0.problem == .contacts || $0.problem == .calendar })
        }
        try await step("an account just added whose address book or calendar its server refused says so on Account added") {
            let added = { (sync: AccountSync) in
                AddAccountOutcome(
                    account: EngineAccount(
                        id: "a9", name: "Own", senderName: "Göran", initials: "", address: "goran@example.org",
                        provider: "standard", sync: sync),
                    signedInAgain: false)
            }
            #expect(added(AccountSync(state: nil, pending: 0, area: "contacts", code: "dav.status.403")).problem == .contacts)
            #expect(added(AccountSync(state: nil, pending: 0, area: "calendar", code: "dav.unauthorized")).problem == .calendar)
            #expect(added(AccountSync(state: nil, pending: 0)).problem == nil)
        }
        try await step("an item opens what it asks for: that account's settings, that address, or its module's page") {
            app.act(on: item("x", anna))
            #expect(app.isShowingSettings && app.settingsAccount == anna)
            let address = AttentionItem(
                id: "x", account: anna, address: "support@example.org", text: "Something", action: .accountSettings)
            app.act(on: address)
            #expect(app.settingsAddress == "support@example.org")
            app.showSettings(account: anna)
            #expect(app.settingsAddress == nil)
            app.isShowingSettings = false
            let module = FakeAttention()
            app.modules.attention = [module]
            let explained = AttentionItem(id: "module.thing", account: anna, text: "Something", action: .explain)
            app.act(on: explained)
            #expect(!app.isShowingSettings)
            #expect(app.explanation(of: explained) != nil && app.explanation(of: item("other.thing", anna)) == nil)
        }
        try await step("a module's items join the account's, narrow to the account in view only for mail, and go when put right") {
            let module = FakeAttention()
            module.reports = [item("module.a", anna), item("module.b", bert), item("module.gone", "gone")]
            app.modules.attention = [module]
            await app.updateAttention()
            #expect(Set(app.attention(for: nil).map(\.id)).isSuperset(of: ["module.a", "module.b"]))
            #expect(app.attention(for: anna).contains { $0.id == "module.a" } && !app.attention(for: anna).contains { $0.id == "module.b" })
            #expect(!app.attention.contains { $0.account == "gone" }, "an item of a removed account is dropped")
            app.scope = .folder(await world.mail.folder(anna, .inbox))
            app.selectedTab = .mail
            #expect(Set(app.attentionInView.map(\.account)) == [anna])
            for tab in [Tab.calendar, .contacts] {
                app.selectedTab = tab
                #expect(Set(app.attentionInView.map(\.account)).isSuperset(of: [anna, bert]))
            }
            module.putRight? { $0.id == "module.a" }
            #expect(!app.attention.contains { $0.id == "module.a" } && app.attention.contains { $0.id == "module.b" })
        }
        try await step("the look asked later wins over a slow report, which does not hold a sync item back") {
            let slow = GatedAttention(account: anna)
            defer { slow.gate.open() }
            app.modules.attention = [slow]
            let first = Task { await app.updateAttention() }
            try await waitUntil("the module was asked") { slow.calls == 1 }
            let second = Task { await app.updateAttention() }
            try await waitUntil("the module asked again") { app.attentionLooks.modules[ObjectIdentifier(slow)]?.wanted != nil }
            await world.mail.changeAccounts { $0.note(anna, area: "mail", code: "no_password") }
            await app.lookAgainAtAttention().value
            #expect(app.attention.contains { $0.id == AttentionItem.id(for: .noPassword) })
            #expect(!app.attention.contains { $0.id == "old" })
            slow.gate.open()
            await first.value
            await second.value
            #expect(slow.calls == 2, "one look after the one under way, not one each")
            #expect(app.attention.contains { $0.id == "new" } && !app.attention.contains { $0.id == "old" })
            await world.mail.changeAccounts { $0.note(anna, area: "mail") }
            app.modules.attention = []
            await app.updateAttention()
        }
        try await step("contacts found outside the domain ask, and an answer puts that right") {
            await world.mail.changeAccounts { $0.change(bert) { $0.cardDAVWaiting = "https://dav.elsewhere.example/" } }
            await app.updateAttention()
            #expect(app.attention(for: bert).filter { $0.action == .accountSettings }.map(\.id) == ["dav.contactsHost"])
            try await app.settings.answerDAVAddress(.contacts, yes: true, for: bert)
            #expect(app.attention(for: bert).isEmpty)
        }
        try await step("a sign-in gone is a sign-in again, and a second tap while one runs does nothing") {
            await world.mail.changeAccounts { accounts in
                accounts.change(cy) { $0.auth = "oauth"; $0.state = "sign_in_needed" }
            }
            await world.mail.hold("accounts.signin")
            await app.reloadEngineAccounts()
            await app.updateAttention()
            let item = try #require(app.attention(for: cy).first)
            #expect(item.action == .signInAgain && app.setup.needsSignInAgain(cy))
            app.act(on: item)
            #expect(app.isSigningIn(cy))
            try await world.mail.whenHeld("accounts.signin")
            app.act(on: item)
            await world.mail.release("accounts.signin")
            try await waitUntil("the sign-in ended") { !app.isSigningIn(cy) }
            #expect(await world.commands("accounts.signin").map(\.params) == [["email": "cy@stub.example", "provider": "stub"]])
        }
        try await step("an account that came here without its secret says what is needed, never 'again'") {
            await world.mail.changeAccounts { accounts in
                accounts.change(cy) {
                    $0.auth = "oauth"; $0.state = "sign_in_needed"; $0.failingArea = "mail"; $0.failingCode = "never_signed_in"
                }
                accounts.change(bert) { $0.state = "sign_in_needed"; $0.failingArea = "mail"; $0.failingCode = "no_password_yet" }
            }
            await app.reloadEngineAccounts()
            await app.updateAttention()
            let item = try #require(app.attention(for: cy).first)
            #expect(item.id == AttentionItem.id(for: .signInFirst) && item.action == .signInAgain)
            #expect(item.text == SyncProblem.signInFirst.reason && item.text != SyncProblem.signInAgain.reason)
            #expect(app.setup.needsSignInAgain(cy) && app.setup.signsInFirst(cy))
            let password = try #require(app.attention(for: bert).first)
            #expect(password.id == AttentionItem.id(for: .passwordFirst) && password.action == .accountSettings)
            #expect(password.text != SyncProblem.signInAgain.reason && app.asksForPassword(bert))
            // A password gone from here some other way is asked for again.
            await world.mail.changeAccounts { $0.change(bert) { $0.failingCode = "no_password" } }
            await app.updateAttention()
            #expect(app.attention(for: bert).map(\.id) == [AttentionItem.id(for: .noPassword)])
            // A sync state told before the account says which part fails: the journal's entry says it.
            await world.mail.changeAccounts { accounts in
                accounts.change(cy) { $0.failingArea = ""; $0.failingCode = "" }
                accounts.note(cy, area: "mail", code: "never_signed_in", failure: "sign_in")
                accounts.change(bert) { $0.state = "synced"; $0.failingArea = ""; $0.failingCode = "" }
            }
            await app.reloadEngineAccounts()
            await app.updateAttention()
            #expect(app.attention(for: cy).map(\.id) == [AttentionItem.id(for: .signInFirst)])
            #expect(app.attention(for: bert).isEmpty && !app.setup.signsInFirst(bert))
            await world.mail.changeAccounts { $0.note(cy, area: "mail") }
            await app.updateAttention()
        }
        try await step("a sign-in the engine fails is told as a sign-in again, not as a switch") {
            await world.mail.changeAccounts { accounts in
                accounts.change(anna) { $0.auth = "oauth"; $0.state = "sign_in_needed" }
                accounts.failing["accounts.signin"] = "server_failed"
            }
            await app.reloadEngineAccounts()
            await app.updateAttention()
            let item = try #require(app.attention(for: anna).first)
            app.act(on: item)
            try await waitUntil("the failure was told") { app.signInFailure != nil }
            #expect(app.signInFailure?.isSwitch == false)
            app.signInFailure = nil
            // Told before the sign-in is over; one asked for until then is taken as the same.
            try await waitUntil("the failed sign-in ended") { !app.isSigningIn(anna) }
            await world.mail.changeAccounts { accounts in
                accounts.change(anna) { $0.auth = "password"; $0.state = "synced" }
                accounts.failing = [:]
            }
            await app.reloadEngineAccounts()
        }
        try await step("a switch to the server's page from the settings that fails is told as one, and one that works shows at once") {
            let first = try #require(app.engineAccounts.first { $0.id == anna })
            await world.mail.changeAccounts { $0.failing["accounts.signin"] = "server_failed" }
            app.switchToServerSignIn(first)
            try await waitUntil("the failure was told") { app.signInFailure != nil }
            #expect(app.signInFailure?.isSwitch == true)
            app.signInFailure = nil
            try await waitUntil("the failed switch ended") { !app.isSigningIn(anna) }
            await world.mail.changeAccounts { $0.failing = [:] }
            let signIns = await world.commands("accounts.signin").count
            // The sync of everything after it is held: the account's settings show the switch at
            // once, never only after every account has synced.
            await world.mail.hold("sync.refresh")
            app.switchToServerSignIn(try #require(app.engineAccounts.first { $0.id == bert }))
            try await waitUntil("the switch shown while the sync after it runs") { app.accountDetails[bert]?.auth == "oauth" }
            await world.mail.release("sync.refresh")
            try await waitUntil("the switch signed in") { !app.isSigningIn(bert) && app.accountDetails[bert]?.auth == "oauth" }
            #expect(await world.commands("accounts.signin").count == signIns + 1)

            // The sheet closed once the server's page answered: the app's sign-in ends as
            // cancelled, but the engine finishes the switch, and the settings show it.
            await world.mail.changeAccounts { accounts in
                accounts.change(bert) { $0.auth = "password" }
            }
            await app.reloadAccountDetails(only: bert)
            await world.mail.hold("accounts.signin")
            app.switchToServerSignIn(try #require(app.engineAccounts.first { $0.id == bert }))
            try await waitUntilAsync("the sign-in sent") { await world.commands("accounts.signin").count == signIns + 2 }
            await world.mail.changeAccounts { accounts in
                accounts.change(bert) { $0.auth = "oauth" }
            }
            app.setup.cancelSignIn()
            await world.mail.release("accounts.signin")
            try await waitUntil("the switch shown after a cancelled sign-in") {
                !app.isSigningIn(bert) && app.accountDetails[bert]?.auth == "oauth"
            }
            #expect(app.signInFailure == nil)
        }
        try await step("the choice of a password shows only where the server offers its page, and a refused password stays on the page") {
            await world.mail.changeAccounts { accounts in
                accounts.change(anna) { $0.serverSignIn = true; $0.auth = "oauth" }
                accounts.change(bert) { $0.serverSignIn = false; $0.auth = "password" }
            }
            await app.reloadAccountDetails()
            #expect(AccountSettingsView.offersSignInChoice(app.accountDetails[anna]))
            #expect(!AccountSettingsView.offersSignInChoice(app.accountDetails[bert]))
            await #expect(throws: AccountSettingsError.refused) { try await app.settings.signInWithPassword("wrong", for: anna) }
            await app.reloadAccountDetails(only: anna)
            #expect(app.accountDetails[anna]?.signsInWithBrowser == true)
            try await app.settings.signInWithPassword("secret", for: anna)
            #expect(app.accountDetails[anna]?.signsInWithBrowser == false)
        }
        try await step("an address goes to the provider claiming it, an account of a missing provider is unavailable, an app-password account never signs in on a page") {
            #expect(await app.setup.provider(claiming: "anna@stub.example")?.id == stub.id)
            #expect(await app.setup.provider(claiming: "anna@example.org") == nil)
            var account = try #require(app.engineAccounts.first { $0.id == anna })
            for known in [AppModel.standard, "own-server", "", "stub"] {
                account.provider = known
                #expect(!app.setup.isUnavailable(account), "\(known)")
            }
            account.provider = "gone"
            #expect(app.setup.isUnavailable(account))
            await world.mail.changeAccounts { accounts in
                accounts.change(bert) { $0.provider = "gone" }
                accounts.change(cy) { $0.provider = "mailer"; $0.state = "sign_in_needed" }
            }
            await app.reloadEngineAccounts()
            #expect(app.composeAccounts.map(\.email).sorted() == ["anna@example.org", "cy@stub.example"])
            #expect(!app.setup.needsSignInAgain(cy), "an app-password account is asked for its password, not the browser")
            await world.mail.changeAccounts { $0.change(cy) { $0.provider = "stub"; $0.state = "sign_in_needed" } }
            await app.reloadEngineAccounts()
            #expect(app.setup.needsSignInAgain(cy))
        }
        try await step("the Mac's attention names the Mac") {
            app.capabilities = .mac
            await world.mail.changeAccounts { $0.note(anna, area: "mail", code: "no_password") }
            await app.refresh()
            let texts = app.attention.filter { $0.id == AttentionItem.id(for: .noPassword) }.map(\.text)
            #expect(texts.contains(SyncProblem.noPassword.reason))
        }
    }

    @Test(.scenario) func signingInOnAProvidersPage() async throws {
        let signedIn: JSONValue = .object([
            "account": .object([
                "id": .string("a1"), "name": .string("Anna"), "address": .string("anna@example.org"),
                "provider": .string("microsoft")
            ])
        ])
        let engine = ScriptedEngine()
        let cancelled = TestGate()
        let answers = Mutex(true)
        await engine.setSessionScript { [engine] request, _, session in
            guard request.command == "accounts.signin" else { return [ScriptedEngine.result(.object([:]))] }
            guard !answers.withLock({ $0 }) else { return [ScriptedEngine.result(signedIn)] }
            await engine.emit(ScriptedEngine.progress("The browser is open at login.example.org: sign in there."), session: session)
            await cancelled.wait()
            return [ScriptedEngine.error("accounts.signin_failed", "cancelled")]
        }
        await engine.setCancelHandler { _ in cancelled.open() }
        defer { cancelled.open() }
        let app = AppModel(client: AppModel.engineClient(engine), host: FakeEngineHost(engine: engine))
        await app.startEngine()
        let closed = Mutex(0)
        app.setup.signInSheet = SignInSheetControl(close: { closed.withLock { $0 += 1 } })

        try await step("the sheet closes when the sign-in answers") {
            let account = try await app.setup.signIn(email: "anna@example.org", provider: "microsoft")
            #expect(account.id == "a1" && closed.withLock { $0 } == 1)
        }
        try await step("cancelling the sheet cancels the sign-in on the engine") {
            answers.withLock { $0 = false }
            let signingIn = Task { () -> ProviderSignInError? in
                do throws(ProviderSignInError) {
                    _ = try await app.setup.signIn(email: "anna@example.org", provider: "microsoft")
                    return nil
                } catch { return error }
            }
            try await waitUntilAsync("the sign-in asked of the engine") {
                await engine.commands.filter { $0.command == "accounts.signin" }.count == 2
            }
            app.setup.cancelSignIn()
            #expect(try await finished(signingIn).get() == .cancelled)
            #expect(await engine.cancelledCommands.map(\.command) == ["accounts.signin"])
        }
        try await step("each failure of a sign-in is told its own cause") {
            let reasons = [
                "declined", "needs_approval", "unreachable", "no_address", "already_added", "other_account", "failed",
                "server_error", "registration"
            ]
            var texts: Set<String> = []
            for reason in reasons {
                let error = ClientError.engine(code: "server_failed", message: "", payload: .object(["reason": .string(reason)]))
                guard case .failed(let text) = AccountSetupModel.signInError(error) else {
                    Issue.record("\(reason) said nothing")
                    continue
                }
                texts.insert(text)
            }
            #expect(texts.count == reasons.count)
            let registration = ClientError.engine(code: "server_failed", message: "", payload: .object(["reason": .string("registration")]))
            #expect(
                AccountSetupModel.signInError(registration, registrationTold: true)
                    != AccountSetupModel.signInError(registration, registrationTold: false), "told only when the report goes")
            let serverError = ClientError.engine(code: "server_failed", message: "", payload: .object(["reason": .string("server_error")]))
            #expect(AccountSetupModel.signInError(serverError, isSwitch: true) != AccountSetupModel.signInError(serverError))
            @MainActor func notGranted(_ sides: [String]) -> ProviderSignInError {
                AccountSetupModel.signInError(.engine(
                    code: "refused", message: "",
                    payload: .object(["reason": .string("not_granted"), "not_granted": .array(sides.map(JSONValue.string))])))
            }
            #expect(notGranted(["calendars"]) != notGranted(["contacts"]))
            #expect(AccountSetupModel.signInError(.engine(code: "cancelled", message: "", payload: nil)) == .cancelled)
            #expect(AccountSettingsView.PasswordResult(failure: .refused) == .refused)
            #expect(AccountSettingsView.PasswordResult(failure: .unreachable) == .unreachable)
            #expect(AccountSettingsView.PasswordResult(failure: .notSaved) == .failed)
        }
    }

    @Test func theNamesAnAccountIsKnownBy() async throws {
        let account = { (name: String, initials: String) in
            EngineAccount(
                id: "a1", name: name, senderName: "Göran Ekström", initials: initials, address: "goran@example.org",
                provider: "standard", sync: AccountSync(state: nil, pending: 0))
        }
        #expect(account("Brightpost", "").badgeInitials == "B" && account("Bright Keep", "").badgeInitials == "BK")
        #expect(account("42letters", "").badgeInitials == "4")
        #expect(account("Brightpost", "vs").badgeInitials == "VS" && account("Brightpost", "ABC").badgeInitials == "ABC")
        #expect(AccountNames.typedInitials("A B") == "AB" && AccountNames.typedInitials("abcd") == "abc")
        #expect(AccountNames.typedInitials("E\u{301}FG") == "E\u{301}F")
        let held = account("Brightpost", "")
        #expect(AccountNames.edited(held, name: " Brightpost ", senderName: "Göran Ekström", initials: "").isEmpty)
        #expect(AccountNames.edited(held, name: " Work ", senderName: "Göran E", initials: " vk ")
            == AccountNames(name: "Work", senderName: "Göran E", initials: "vk"))
        #expect(AccountNames.edited(held, name: "  ", senderName: "Göran Ekström", initials: "") == AccountNames(name: ""))
    }
}
