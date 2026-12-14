// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import OutwrightClient

/// Why a change to an account was not made.
public enum AccountSettingsError: Error, Sendable, Equatable {
    /// The engine did not make the change (it is not answering, or refused it).
    case notSaved
    /// The servers did not take the password; nothing was kept.
    case refused
    /// A server could not be reached, or failed; nothing was kept.
    case unreachable
    /// The owner did not give Outwright access to the iPhone's Contacts.
    case contactsDenied
    /// The iPhone's Contacts refused a change.
    case phoneContacts
    /// Blanking an address would lose changes not on the server yet: the owner says yes first.
    case loses(DAVLoss)

    /// The engine's refusal as the screens say it: the servers' answer to a sign-in, else not saved.
    init(_ error: ClientError) {
        if let loss = DAVLoss(error) {
            self = .loses(loss)
            return
        }
        guard case .engine(let code, _, _) = error else {
            self = .notSaved
            return
        }
        switch code {
        case "sign_in_needed": self = .refused
        case "server_failed": self = .unreachable
        default: self = .notSaved
        }
    }
}

/// What the owner changed of an account's names: nil is left as it is; a blank name or blank
/// initials give the account back its own.
public struct AccountNames: Sendable, Equatable {
    /// How many initials an account's badge takes.
    static let maxInitials = 3

    public var name: String?
    public var senderName: String?
    public var initials: String?

    public init(name: String? = nil, senderName: String? = nil, initials: String? = nil) {
        self.name = name
        self.senderName = senderName
        self.initials = initials
    }

    /// Initials as the field keeps them while typed: what the engine takes, at most three
    /// characters as it counts them (Unicode scalars) and none of them a space.
    static func typedInitials(_ typed: String) -> String {
        var kept = String.UnicodeScalarView()
        let typable = typed.unicodeScalars.filter {
            !$0.properties.isWhitespace && $0.properties.generalCategory != .control
        }
        for scalar in typable {
            guard kept.count < maxInitials else { break }
            kept.append(scalar)
        }
        return String(kept)
    }

    /// Whether anything changed.
    public var isEmpty: Bool { name == nil && senderName == nil && initials == nil }

    /// What the owner changed of the account's names on its settings, each trimmed.
    static func edited(_ account: EngineAccount, name: String, senderName: String, initials: String) -> AccountNames {
        let changed = { (typed: String, held: String) -> String? in
            let typed = typed.trimmingCharacters(in: .whitespaces)
            return typed == held ? nil : typed
        }
        return AccountNames(
            name: changed(name, account.name), senderName: changed(senderName, account.senderName),
            initials: changed(initials, account.initials))
    }
}

/// What of an account has not reached its server yet, and would be lost with it.
public struct UnsentWork: Equatable, Sendable {
    /// Queued changes other than messages to send: to mail, contacts and events.
    public var changes: Int
    /// Messages queued to be sent.
    public var messages: Int

    public var isEmpty: Bool { changes == 0 && messages == 0 }
}

/// An account being removed, and how far the deletion of its mail has got once the engine tells.
public struct AccountRemoval: Equatable, Sendable {
    public let account: String
    public var progress: RemoveProgress?
}

/// An account's settings, changed on the engine: its name and signature, its password, its CalDAV
/// and CardDAV addresses and switches, the copy of its contacts on the iPhone, removing it. Each
/// change reads the account's settings again (`AppModel.accountDetails`), which the screens show.
extension SettingsModel {
    /// Forgets the account: switches its push off first (a failure there does not stop the
    /// removal), then the engine removes it with everything kept of it and its password and token
    /// (the server keeps everything), and the contacts it saved to the iPhone's Contacts go. A
    /// folder of it in view gives way to every account's Inbox. While it runs, `removal` names it
    /// and how far the deletion of its mail has got. A removal cut off part way (the app suspended)
    /// is no failure: the engine lists the account as leaving and finishes it (`finishRemovals`).
    public func removeAccount(_ id: String) async throws(AccountSettingsError) {
        guard let app, removal == nil else { throw .notSaved }
        let address = app.engineAccounts.first { $0.id == id }?.address
        // Named from the start, so no removal cut off is finished beside it meanwhile.
        removal = AccountRemoval(account: id)
        if app.push.support != nil {
            await onEngine { client throws(ClientError) in try await client.disablePush(account: id) }
        }
        if await remove(id, address: address) { return }
        // Cut off by the app's suspension: the engine cannot be asked now, and the removal goes on
        // once it answers again (`finishRemovals`).
        if app.engineSuspended { return }
        // Cut off otherwise part way: the account is leaving, and the engine finishes it; Settings
        // lists it as being removed meanwhile.
        await app.reloadEngineAccounts()
        guard app.engineLeaving.contains(where: { $0.id == id }) else { throw .notSaved }
    }

    /// Finishes every removal the engine lists as cut off (the app suspended while it ran), one at a
    /// time, showing each as `removal` while it runs; one cut off again goes on the next time. Each
    /// removal finished reads the accounts again (`remove`); with none cut off nothing more is read.
    public func finishRemovals() async {
        guard removal == nil else { return }
        guard let list = await onEngine({ client throws(ClientError) in try await client.accountList() }) else {
            return
        }
        for leaving in list.leaving {
            guard removal == nil else { return }
            _ = await remove(leaving.id, address: leaving.address.isEmpty ? nil : leaving.address)
        }
    }

    /// Has the engine remove the account (`accounts.remove`), named by `removal` with how far the
    /// deletion of its mail has got, then the phone contacts made for it go and a folder of it in
    /// view gives way to every account's Inbox. Whether the engine removed it.
    private func remove(_ id: String, address: String?) async -> Bool {
        removal = AccountRemoval(account: id)
        let (steps, tell) = AsyncStream.makeStream(of: RemoveProgress.self, bufferingPolicy: .bufferingNewest(1))
        let shown = Task { for await step in steps { removal?.progress = step } }
        defer {
            tell.finish()
            shown.cancel()
            removal = nil
        }
        guard let app else { return false }
        let removed = await onEngineResult { client throws(ClientError) in
            try await client.removeAccount(id) { tell.yield($0) }
        }
        if case .failure = removed { return false }
        // The phone contacts made for it go too; what fails now goes when its contacts next change.
        if let address, let phoneExport = app.phoneExport {
            phoneExport.setSaves(false, address)
            try? await app.exportToPhone(address)
        }
        if app.engineFolders.first(where: { $0.id == app.scope.folder })?.account == id {
            app.openAllInboxes()
        }
        await app.reloadEngineAccounts()
        await app.reloadEngineFolders()
        if case .folder(let folder) = app.scope, !app.engineFolders.contains(where: { $0.id == folder }) {
            app.openAllInboxes()
        }
        return true
    }

    /// What would be lost by removing the account now: the engine's changes waiting for the server
    /// (`mail.pending`, `contacts.pending`, `calendar.pending`); nil when any of them could not be
    /// read, which is never taken as nothing to lose. An account the engine no longer has has none.
    public func unsentWork(of id: String) async -> UnsentWork? {
        guard let app else { return nil }
        guard app.engineAccounts.contains(where: { $0.id == id }) else { return UnsentWork(changes: 0, messages: 0) }
        let counted = await onEngineResult { client throws(ClientError) in
            let pending = try await client.pending(account: id)
            let events = try await client.pendingEventChanges(account: id)
            let contacts = try await client.pendingContactChanges(account: id)
            let messages = pending.filter(\.isSend).count
            return UnsentWork(changes: pending.count - messages + contacts + events, messages: messages)
        }
        guard case .success(let work) = counted else { return nil }
        return work
    }

    /// Checks the new password with both servers, then the engine keeps it in place of the old
    /// (`accounts.set`).
    public func changePassword(_ password: String, for id: String) async throws(AccountSettingsError) {
        let changed = await onEngineResult { client throws(ClientError) in
            try await client.changePassword(id, password: password)
        }
        if case .failure(let error) = changed { throw AccountSettingsError(error) }
    }

    /// What the owner changed of the account's name, sender name and initials (`accounts.set`).
    public func updateAccount(_ id: String, _ names: AccountNames) async throws(AccountSettingsError) {
        let updated = await onEngineResult { client throws(ClientError) in
            try await client.updateAccount(id, name: names.name, senderName: names.senderName, initials: names.initials)
        }
        if case .failure(let error) = updated { throw AccountSettingsError(error) }
        await app?.reloadEngineAccounts()
    }

    /// The account's signature as the engine has it (`signature.<account>`); nil when it could not be read.
    public func signature(of id: String) async -> String? {
        let key = "signature.\(id)"
        let setting = await onEngine { client throws(ClientError) in try await client.setting(key) } ?? nil
        return setting?.string
    }

    /// Keeps the account's signature on the engine (`signature.<account>`), in the next message
    /// written from it.
    public func setSignature(_ signature: String, for id: String) async throws(AccountSettingsError) {
        let set = await onEngineResult { client throws(ClientError) in
            try await client.setSetting("signature.\(id)", to: signature)
        }
        if case .failure = set { throw .notSaved }
    }

    /// The owner said yes or no to the CalDAV or CardDAV address found outside the account's
    /// domain (`accounts.dav_confirm`): a yes uses it from the next sync on; a no sends no password
    /// there and looks for none again, and what that side held here goes when it is left without
    /// an address.
    public func answerDAVAddress(_ kind: DAVKind, yes: Bool, for id: String) async throws(AccountSettingsError) {
        let answered = await onEngineResult { client throws(ClientError) in
            try await client.answerDAVAddress(account: id, kind: kind, yes: yes)
        }
        try await took(answered, id)
    }

    /// The CalDAV and CardDAV addresses the owner typed, in one change (nil: left as it is; blank:
    /// none, and none is looked for again) (`accounts.set`). Each replaces any address waiting to be
    /// confirmed. Without one the account's calendars or contacts go from this phone (the server
    /// keeps them), unsent changes with them: the engine asks first (`.loses`), and `chosen` is the
    /// owner's yes.
    public func setDAVAddresses(
        calDAV: String?, cardDAV: String?, for id: String, chosen: Bool = false
    ) async throws(AccountSettingsError) {
        let calDAV = calDAV?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cardDAV = cardDAV?.trimmingCharacters(in: .whitespacesAndNewlines)
        let set = await onEngineResult { client throws(ClientError) in
            try await client.setDAVAddresses(account: id, calDAV: calDAV, cardDAV: cardDAV, chosen: chosen)
        }
        switch set {
        case .success(let kept): app?.accountDetails[id] = kept
        case .failure(let error): throw AccountSettingsError(error)
        }
    }

    /// The account's Use JMAP: the engine syncs its mail over JMAP where the server offers it, or
    /// over IMAP when it is off, moving the account by itself.
    public func setUseJMAP(_ isOn: Bool, for id: String) async throws(AccountSettingsError) {
        let set = await onEngineResult { client throws(ClientError) in
            try await client.setUseJMAP(account: id, isOn: isOn)
        }
        switch set {
        case .success(let kept): app?.accountDetails[id] = kept
        case .failure(let error): throw AccountSettingsError(error)
        }
    }

    /// The account's calendars or contacts on or off (#60), as the engine's `caldav.<account>` and
    /// `carddav.<account>` settings. Off: the address is kept but unused, none is looked for, and
    /// what that side held here goes (the server keeps it), unsent changes with it: ask first
    /// (`unsentChanges`). On: the address kept is used, or one is looked for on the next refresh.
    public func setDAVOn(_ kind: DAVKind, _ isOn: Bool, for id: String) async throws(AccountSettingsError) {
        let key = "\(kind == .calendars ? "caldav" : "carddav").\(id)"
        let set = await onEngineResult { client throws(ClientError) in try await client.setSetting(key, to: isOn) }
        if case .failure = set { throw .notSaved }
        if isOn {
            await onEngine { client throws(ClientError) in try await client.lookForDAVAgain(account: id) }
        }
        await app?.reloadAccountDetails(only: id)
    }

    /// Changes of the account's calendars or contacts not on its server yet: lost if that side is
    /// turned off now (`calendar.pending`, `contacts.pending`); nil when they could not be counted.
    public func unsentChanges(_ kind: DAVKind, of id: String) async -> Int? {
        switch kind {
        case .calendars:
            await onEngine { client throws(ClientError) in try await client.pendingEventChanges(account: id) }
        case .contacts:
            await onEngine { client throws(ClientError) in try await client.pendingContactChanges(account: id) }
        }
    }

    /// Brings one account's calendars or contacts in step (after an address changed), not its mail.
    public func refreshDAV(_ kind: DAVKind, of id: String) async {
        let area: RefreshArea = kind == .calendars ? .calendars : .contacts
        await onEngine { client throws(ClientError) in try await client.refresh(area: area, account: id) }
        await app?.reloadAccountDetails(only: id)
        await app?.updateAttention()
    }

    /// An account change the engine answered with the account's settings: they are kept; a
    /// refusal is thrown.
    private func took(
        _ answer: Result<EngineAccountDetails, ClientError>, _ id: String
    ) async throws(AccountSettingsError) {
        switch answer {
        case .success(let details):
            app?.accountDetails[id] = details
        case .failure(let error):
            throw AccountSettingsError(error)
        }
    }

    /// Makes the calendar the one new events go to, on the engine.
    public func setDefaultCalendar(_ id: String) async throws(AccountSettingsError) {
        let set = await onEngineResult { client throws(ClientError) in try await client.setDefaultCalendar(id) }
        if case .failure = set {
            throw .notSaved
        }
    }

    /// Turns saving the account's contacts to the iPhone's Contacts on (asking for access first;
    /// refused, it stays off) or off, which deletes the phone contacts Outwright made for it and
    /// nothing else. The copy is brought in step at once.
    public func setSavesContactsToPhone(_ isOn: Bool, for account: String) async throws(AccountSettingsError) {
        guard let app, let phoneExport = app.phoneExport,
            let address = app.engineAccounts.first(where: { $0.id == account })?.address
        else { return }
        if isOn {
            guard await phoneExport.requestAccess() else { throw .contactsDenied }
        }
        phoneExport.setSaves(isOn, address)
        do throws(PhoneContactsError) {
            try await app.exportToPhone(address)
        } catch {
            guard error == .denied else { throw .phoneContacts }
            // Access was taken back since the question: the setting goes back off.
            if isOn { phoneExport.setSaves(false, address) }
            throw .contactsDenied
        }
    }
}

/// What the account's Sync calendar or Sync contacts switch did.
enum DAVSwitchOutcome: Equatable {
    case done
    /// Off with changes not on the server yet: nothing changed, the owner is asked first.
    case asks(unsent: Int)
    case notSaved
}

extension SettingsModel {
    /// The account's calendar or contacts switch moved: off with unsent changes asks first, unless
    /// the owner already said yes; else it is turned, and that side synced at once when on.
    func switchDAV(_ kind: DAVKind, on isOn: Bool, for id: String, confirmed: Bool = false) async -> DAVSwitchOutcome {
        if !isOn, !confirmed {
            // Changes that cannot be counted may be lost: nothing is turned off until they can be.
            guard let count = await unsentChanges(kind, of: id) else { return .notSaved }
            if count > 0 { return .asks(unsent: count) }
        }
        do throws(AccountSettingsError) {
            try await setDAVOn(kind, isOn, for: id)
        } catch {
            return .notSaved
        }
        if isOn { await refreshDAV(kind, of: id) }
        return .done
    }

    /// The owner's yes (used from the next sync, which follows at once) or no to the address found
    /// outside the domain; false when it could not be kept.
    func answerFoundDAVAddress(_ kind: DAVKind, yes: Bool, for id: String) async -> Bool {
        do throws(AccountSettingsError) {
            try await answerDAVAddress(kind, yes: yes, for: id)
        } catch {
            return false
        }
        if yes { await refreshDAV(kind, of: id) }
        return true
    }
}
