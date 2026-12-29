// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
public import SwiftUI

/// What needs the owner's attention, per account: sync problems, what the accounts themselves ask
/// (a contacts or calendar address outside the domain), and what the modules report.
extension AppModel {
    /// Every item of every account there is.
    public var attention: [AttentionItem] {
        let ids = Set(engineAccounts.map(\.id))
        let hosts = engineAccounts.compactMap { accountDetails[$0.id] }.flatMap(AttentionItem.davHosts)
        return reportedAttention.filter { ids.contains($0.account) } + hosts
    }

    /// The page an `explain` item opens, from the module that reported it; nil: none explains it.
    public func explanation(of item: AttentionItem) -> AnyView? {
        modules.attention.lazy.compactMap { $0.explanation(of: item) }.first
    }

    /// The account's items; nil: every account's.
    public func attention(for account: String?) -> [AttentionItem] {
        guard let account else { return attention }
        return attention.filter { $0.account == account }
    }

    /// What the tab in view shows: Mail the account in view's items (every account's in All
    /// accounts), Calendar and Contacts, which are of every account, every account's.
    public var attentionInView: [AttentionItem] {
        attention(for: selectedTab == .mail ? engineAccountInView?.id : nil)
    }

    /// Looks again at what needs the owner's attention, and answers once a look begun after this
    /// call has ended, the modules' reports it asked for with it. One look runs at a time, and calls
    /// while it runs are one more look after it: a burst of `attention` broadcasts is two reads, never
    /// one each.
    public func updateAttention() async {
        await lookAgainAtAttention().value
        await settleModuleAttention()
    }

    /// Asks for a look at attention without waiting for it: the one under way, which looks once
    /// more after what it is doing.
    @discardableResult
    func lookAgainAtAttention() -> Task<Void, Never> {
        attentionLooks.wanted = true
        let look = attentionLooks.running ?? Task { [weak self] in
            while let self, self.attentionLooks.wanted {
                self.attentionLooks.wanted = false
                await self.lookAtAttention()
            }
            self?.attentionLooks.running = nil
        }
        attentionLooks.running = look
        return look
    }

    /// Waits for the look under way, if any, and the modules' reports (for tests).
    func settleAttention() async {
        await attentionLooks.running?.value
        await settleModuleAttention()
    }

    /// Waits for the modules' reports under way.
    private func settleModuleAttention() async {
        while let running = attentionLooks.modules.values.lazy.compactMap(\.running).first {
            await running.value
        }
    }

    /// One look: the accounts' settings (for the addresses waiting for a yes) and `accounts.list`,
    /// whose accounts carry their sync state and what the engine says needs attention about them;
    /// the iPhone's Contacts and the folder refusals, shown at once; then each module is asked for its
    /// report, which shows when it comes and never holds the look (a module may ask the network).
    /// Nothing is read of the journal or the queue: the engine says what they come to. A daemon from
    /// before it said so (no `attention`) has its accounts' newest journal entries read instead, as then.
    private func lookAtAttention() async {
        await reloadAccountDetails()
        let current = await accountsWithTheirAttention()
        let unsaid = Set(current.filter { $0.attention == nil }.map(\.id))
        let newest = unsaid.isEmpty ? [:] : await newestJournalEntries(of: unsaid)
        let phone = phoneExportProblems
        let problems = current.compactMap { account -> AccountProblem? in
            if let problem = Self.problem(account, newest[account.id]) {
                return AccountProblem(account: account.id, problem: problem)
            }
            // The iPhone's Contacts did not take the account's copy.
            return phone[account.address.lowercased()].map { _ in
                AccountProblem(account: account.id, problem: .phoneContacts)
            }
        }
        var items = problems.map { AttentionItem($0) }
        var refusals: [String: MailFolderRefusal] = [:]
        for refusal in folderChanges.refused {
            refusals[refusal.account] = refusal
        }
        for account in current {
            guard let refusal = refusals[account.id] else { continue }
            let format = refusal.gaveUp
                ? L10n.string("The change to “%@” didn't reach the server, so it was undone.")
                : L10n.string("The server refused the change to “%@”, so it was undone.")
            let text = String(format: format, refusal.name)
            items.append(AttentionItem(id: "folders.refused", account: account.id, text: text, action: .dismiss))
        }
        items += autoRepliesItems(current)
        if syncProblems != problems { syncProblems = problems }
        attentionLooks.core = items
        publishAttention()
        // Set with the banner it belongs to.
        let shown = refusals.mapValues(\.id)
        if shownFolderRefusals != shown { shownFolderRefusals = shown }
        // A folder made here that the server refused is gone: it isn't left in view.
        leaveVanishedFolder()
        for module in modules.attention { askForReport(of: module, about: current) }
    }

    /// The look's items, then each module's last report, as `attention` shows them.
    private func publishAttention() {
        let reports = modules.attention.flatMap { attentionLooks.modules[ObjectIdentifier($0)]?.items ?? [] }
        let items = attentionLooks.core + reports
        if reportedAttention != items { reportedAttention = items }
    }

    /// Asks the module for its report on `accounts` without waiting for it. One report of a module
    /// runs at a time; asked while it runs, it reports once more after, on the newest accounts.
    private func askForReport(of module: any AccountAttention, about accounts: [EngineAccount]) {
        let key = ObjectIdentifier(module)
        if attentionLooks.modules[key] == nil {
            module.revisions { [weak self] isPutRight in self?.putRight(of: key, isPutRight) }
        }
        attentionLooks.modules[key, default: ModuleAttentionLook()].wanted = accounts
        attentionLooks.modules[key]?.accounts = accounts
        guard attentionLooks.modules[key]?.running == nil else { return }
        attentionLooks.modules[key]?.running = Task { [weak self, weak module] in
            while let self, let module, let accounts = self.attentionLooks.modules[key]?.wanted {
                self.attentionLooks.modules[key]?.wanted = nil
                let revisions = self.attentionLooks.modules[key]?.revisions
                let items = await module.items(for: accounts)
                // Revised meanwhile: this report is older than what shows, and the next one is wanted.
                guard self.attentionLooks.modules[key]?.revisions == revisions else { continue }
                self.attentionLooks.modules[key]?.items = items
                self.publishAttention()
            }
            self?.attentionLooks.modules[key]?.running = nil
        }
    }

    /// A module found some of its items put right without a look: they go at once. A report under
    /// way began before, so it is dropped and the module reports once more after it.
    private func putRight(of key: ObjectIdentifier, _ isPutRight: (AttentionItem) -> Bool) {
        guard var look = attentionLooks.modules[key] else { return }
        look.items.removeAll(where: isPutRight)
        look.revisions &+= 1
        if look.running != nil, look.wanted == nil { look.wanted = look.accounts }
        attentionLooks.modules[key] = look
        publishAttention()
    }

    /// An item was tapped: Drafts, the provider's sign-in, or the account's settings (the extra
    /// address's page, for an item about one).
    public func act(on item: AttentionItem) {
        switch item.action {
        case .drafts:
            isShowingSettings = false
            openDrafts(ofEngine: item.account)
        case .signInAgain:
            guard let account = engineAccounts.first(where: { $0.id == item.account }),
                let provider = setup.signInAgainProvider(of: account)
            else {
                showSettings(account: item.account)
                return
            }
            signIn(account, provider: provider)
        case .accountSettings:
            showSettings(account: item.account, address: item.address)
        case .explain:
            // The view tapped opens the page itself (`explanation(of:)`), in its own window.
            break
        case .dismiss:
            // Only the refusal shown: a newer one written since stays to be seen.
            let shown = shownFolderRefusals[item.account]
            Task {
                if let shown {
                    await onEngine { client throws(ClientError) in try await client.dismissFolderRefusal(shown) }
                }
                await reloadFolderChanges()
                await updateAttention()
            }
        }
    }

    /// Signs the account in in the browser with `provider`, once at a time per account; a failure is
    /// told (`signInFailure`), and what the sign-in put right goes.
    /// `isSwitch`: a password account's switch to its server's sign-in, told as one when it fails.
    private func signIn(_ account: EngineAccount, provider: String, isSwitch: Bool = false) {
        guard !signingIn.contains(account.id) else { return }
        signingIn.insert(account.id)
        Task {
            defer { signingIn.remove(account.id) }
            var signedIn = true
            do throws(ProviderSignInError) {
                _ = try await setup.signIn(email: account.address, provider: provider, isSwitch: isSwitch)
            } catch {
                if case .failed(let text) = error { signInFailure = SignInFailure(text: text, isSwitch: isSwitch) }
                signedIn = false
            }
            // How the account signs in now shows at once, however the sign-in ended here: one the
            // owner cancelled after the server's page answered is finished by the engine all the
            // same. The sync of everything after a sign-in can take minutes on a large mailbox.
            await reloadEngineAccounts()
            await reloadAccountDetails(only: account.id)
            if signedIn { await refresh() }
        }
    }

    /// A password account of the owner's own server signs in on the server's page from now on: the
    /// engine switches it once the sign-in there has worked.
    func switchToServerSignIn(_ account: EngineAccount) {
        signIn(account, provider: AppModel.standard, isSwitch: true)
    }

    /// A banner's sign-in for the account is under way.
    public func isSigningIn(_ account: String) -> Bool {
        signingIn.contains(account)
    }

    /// The account has a sign-in or password problem, which its password field puts right.
    func asksForPassword(_ account: String) -> Bool {
        let ids = [SyncProblem.signIn, .noPassword, .passwordFirst].map(AttentionItem.id(for:))
        return attention(for: account).contains { ids.contains($0.id) }
    }

    /// The accounts shown, each with the part the engine says is failing now and what it says needs
    /// attention (`accounts.list`'s, which the `sync` broadcast leaves out); as they are when the
    /// engine doesn't answer. The accounts kept are brought in step with it, when that changes them.
    func accountsWithTheirAttention() async -> [EngineAccount] {
        guard let listed = await onEngine({ client throws(ClientError) in try await client.accounts() }) else {
            return engineAccounts
        }
        let read = Dictionary(listed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func withAttention(_ account: EngineAccount) -> EngineAccount {
            guard let fresh = read[account.id] else { return account }
            var account = account
            account.sync.area = fresh.sync.area
            account.sync.code = fresh.sync.code
            account.attention = fresh.attention
            return account
        }
        // The accounts as they are now (a sync state may have moved while this was read), given what
        // was read; kept only when that makes them another: much that shows reads them.
        let kept = heldAccounts.map(withAttention)
        if kept != heldAccounts { heldAccounts = kept }
        return engineAccounts
    }

    /// An account's problem: a sign-in gone (its sync state), else mail its organization blocks
    /// (no send goes through to clear a refused one), else a refused send (back in Drafts), else what
    /// its newest mail sync failed with, else what a send still waiting in the queue failed with,
    /// else the contacts or calendar the engine says are failing. The engine says which of the
    /// mail and send failures stand (`accounts.list`'s `attention`); a daemon from before that has
    /// them worked out from its journal's `newest` entries, as then.
    static func problem(_ account: EngineAccount, _ newest: NewestEntries? = nil) -> SyncProblem? {
        if account.sync.state == .signInNeeded { return signInProblem(account, newest) }
        let mail = account.attention.map(mailProblem) ?? journalProblem(newest)
        return mail ?? otherProblem(account.sync)
    }

    /// Why an account waits for the owner to sign in: a secret this device never had, or a password
    /// gone, is named by the mail's code (the sync's, else the journal's); anything else is a sign-in
    /// again.
    private static func signInProblem(_ account: EngineAccount, _ newest: NewestEntries?) -> SyncProblem {
        let listed = account.attention?.first { $0.id == "mail.failed" }?.code
        let code = account.sync.area == "mail" ? account.sync.code : listed ?? newest?.mail?.code ?? ""
        let named = SyncProblem(code: code)
        guard let named, [.signInFirst, .passwordFirst, .noPassword].contains(named) else { return .signInAgain }
        return named
    }

    private static func mailProblem(_ attention: [EngineAttention]) -> SyncProblem? {
        let mail = attention.first { $0.id == "mail.failed" }
            .flatMap { SyncProblem(code: $0.code, failure: $0.failure) }
        if mail == .mailBlocked { return .mailBlocked }
        guard let send = attention.first(where: { $0.id == "send.failed" }), !send.code.isEmpty else {
            return mail
        }
        // A refused send stays until a later send of the account goes through.
        guard send.failure != .refused else { return .notSent }
        return mail ?? SyncProblem(code: send.code, failure: send.failure)
    }

    /// The mail and send problem as the journal's newest entries say it: a refused send newer than
    /// the last mail sync, else the mail sync's failure, else a failed send still waiting in the queue.
    private static func journalProblem(_ newest: NewestEntries?) -> SyncProblem? {
        let mail = newest?.mail.flatMap { SyncProblem(code: $0.code, failure: $0.failure) }
        if mail == .mailBlocked { return .mailBlocked }
        guard let send = newest?.send, let refused = SyncProblem(send: send) else { return mail }
        if refused == .notSent { return .notSent }
        guard newest?.sendWaiting == true else { return mail }
        return mail ?? refused
    }

    /// Each account's newest mail and send entries in the journal, newest first, read until every
    /// account has both or the journal (at most a few pages of it) ends: for a daemon whose
    /// `accounts.list` says nothing of attention.
    func newestJournalEntries(of accounts: Set<String>) async -> [String: NewestEntries] {
        var found: [String: NewestEntries] = [:]
        var cursor: String?
        for _ in 0..<Self.journalPages {
            let from = cursor
            guard let page = await onEngine({ client throws(ClientError) in
                try await client.journal(limit: Self.journalPage, cursor: from)
            }) else { break }
            for entry in page.entries where accounts.contains(entry.account) {
                var newest = found[entry.account] ?? NewestEntries()
                if newest.take(entry) { found[entry.account] = newest }
            }
            let done = accounts.allSatisfy { found[$0]?.mail != nil && found[$0]?.send != nil }
            guard !done, let next = page.next else { break }
            cursor = next
        }
        // Only an account whose newest send is to be tried again asks the queue whether a send it
        // tried still waits; when the engine doesn't say, one is taken as waiting, so it is said.
        let retried = found.filter { $0.value.send.map { !$0.code.isEmpty && $0.failure != .refused } ?? false }.keys
        guard !retried.isEmpty else { return found }
        let waiting = await onEngine { client throws(ClientError) in try await client.pending() }
        for account in retried {
            found[account]?.sendWaiting =
                waiting?.contains { $0.isSend && $0.account == account && $0.attempts > 0 } ?? true
        }
        return found
    }

    /// How many journal entries a look reads at a time, and in how many pages at most.
    static let journalPage = 500
    static let journalPages = 4

    /// The contacts or calendar the engine says are failing.
    private static func otherProblem(_ sync: AccountSync) -> SyncProblem? {
        guard !sync.code.isEmpty else { return nil }
        switch sync.area {
        case "contacts": return .contacts
        case "calendar": return .calendar
        default: return nil
        }
    }
}

/// The look at what needs the owner's attention under way, and whether another is wanted after it.
struct AttentionLooks {
    var running: Task<Void, Never>?
    var wanted = false
    /// What the last look found apart from the modules (sync problems, refused folder changes).
    var core: [AttentionItem] = []
    /// Each module's last report, and its report under way, by the module: a module that asks the
    /// network never holds the rest of attention back.
    var modules: [ObjectIdentifier: ModuleAttentionLook] = [:]
}

/// A module's last report, its report under way, and the accounts of the one wanted after it.
struct ModuleAttentionLook {
    var items: [AttentionItem] = []
    var running: Task<Void, Never>?
    var wanted: [EngineAccount]?
    /// The accounts of the last report asked for.
    var accounts: [EngineAccount] = []
    /// How many revisions the module made without a look.
    var revisions = 0
}

/// An account's newest mail sync and send in the journal, and whether a send of it still waits.
struct NewestEntries: Sendable {
    var mail: JournalEntry?
    var send: JournalEntry?
    /// A send of the account that was tried waits in the queue to be tried again.
    var sendWaiting = false

    /// Keeps the entry when it is the first of its area read (the journal is read newest first);
    /// whether it was kept.
    mutating func take(_ entry: JournalEntry) -> Bool {
        switch entry.area {
        case "mail" where mail == nil: mail = entry
        case "send" where send == nil: send = entry
        default: return false
        }
        return true
    }
}
