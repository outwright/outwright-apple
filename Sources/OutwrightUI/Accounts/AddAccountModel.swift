// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import Observation
public import OutwrightClient

/// Why an account was not added. Never carries the password.
public enum AddAccountError: Error, Sendable, Equatable {
    /// Address, password or a server is missing.
    case incomplete
    /// A server found for the address is outside its domain and the owner has not said yes to it.
    case serversNotConfirmed
    /// An account with this address is already on the phone.
    case alreadyAdded
    /// The servers did not take the user name and password.
    case refused
    /// The incoming or outgoing server could not be reached, or failed.
    case unreachable
    /// The engine could not add it (it is not answering, or refused it otherwise).
    case notAdded
    /// The sign-in on the server's own page ended without an account: closed by the owner, or
    /// failed, with what to tell the owner.
    case signIn(ProviderSignInError)
}

/// Adding an account: the address first, and Continue takes it to the sign-in of the provider
/// that claims it (`proceed`), or else to the owner's own server. Only when the lookup for an
/// address no provider claims finds no servers are the build's providers offered as well
/// (`offersProviders`), for an organization whose mail goes through another company first.
///
/// Adding an account on the owner's own server: the address, the servers and the calendars' and
/// contacts' addresses its domain names (the engine's `accounts.discover`), filled in, and the
/// password; the engine adds it (`accounts.add`) once IMAP and SMTP both take the password. What
/// the lookup found outside the address's domain is asked about at Connect, before anything goes
/// to the engine, so no password goes there before the owner's yes; anything the engine itself
/// still finds outside (`owner_choice`) is asked the same way, and the add made again with the yes.
/// Where the servers offer a sign-in by OAuth (the lookup's `oauth`), the password is still asked
/// first, and the owner may choose the server's page instead (`prefersServersPage`): Connect then
/// signs in there in the browser (`accounts.signin`), after the same question.
@Observable @MainActor
public final class AddAccountModel {
    public var email = "" {
        // Another address needs its own lookup; the form below it goes until then.
        didSet {
            guard email != oldValue else { return }
            hasLookedUp = false
            // What was allowed or filled in for the old address does not carry over to the new one.
            askedHosts = []
            confirmedHosts = []
            // The servers found for the old address are forgotten, so none goes with the password
            // for the new one before its own lookup; an address typed by the owner stays.
            discovered = nil
            imap = nil
            smtp = nil
            if let foundCalDAV, calDAV == foundCalDAV { calDAV = "" }
            if let foundCardDAV, cardDAV == foundCardDAV { cardDAV = "" }
            foundCalDAV = nil
            foundCardDAV = nil
            foundOutside = []
            if user == autoFilledUser { user = "" }
            autoFilledUser = nil
            appPassword = nil
            appPasswordProvider = nil
            isOnOfferedProvider = false
            providerPassword = ""
            refusedText = nil
            prefersServersPage = false
        }
    }
    /// The owner chose the sign-in on the page its servers offer over a password ("Sign in on your
    /// server's page instead"): no password is asked. A password is the first choice, since it
    /// travels to a new device with the setup and a token does not.
    public var prefersServersPage = false
    /// The owner's own server offers a sign-in in the browser, which the owner may take or not.
    public var offersServersPage: Bool {
        discovered?.oauth == true && appPassword == nil && !isOnOfferedProvider
    }
    /// The owner's own server offers a sign-in in the browser and the owner chose it: no password
    /// is asked, and Connect signs in on the server's page.
    public var usesBrowser: Bool {
        offersServersPage && prefersServersPage
    }
    /// Connect can go: an address, and a password unless the server's page signs in.
    public var isComplete: Bool { isAddressValid && (usesBrowser || !typedPassword.isEmpty) }
    /// One of the offered providers was chosen, so its app password is asked on a step of its own
    /// and the own server's form below it stays as the owner left it.
    public private(set) var isOnOfferedProvider = false
    /// The app password typed on an offered provider's step, kept apart from the own server's
    /// `password` so neither goes to the other's servers.
    public var providerPassword = ""
    /// The password Connect sends: the step's while an offered provider is chosen.
    public var typedPassword: String { isOnOfferedProvider ? providerPassword : password }
    /// The provider `appPassword` is of.
    private var appPasswordProvider: String?
    /// The address is a provider's whose accounts sign in with an app password: the form asks for
    /// that alone, with the provider's help, and the servers stay the engine's.
    public private(set) var appPassword: AppPasswordSignIn?
    /// What to say for a refused password, in the provider's words; nil for the usual.
    public private(set) var refusedText: String?
    public var name = ""
    public var password = ""
    /// The user name for both servers; the address when left empty.
    public var user = ""
    public var imap: EngineServer?
    public var smtp: EngineServer?
    public private(set) var discovered: EngineDiscovery?
    /// The owner's own server was looked up for the address in the field, and the form below it is shown.
    public private(set) var hasLookedUp = false
    /// The form under the address has been shown once, so the first run's welcome does not come back
    /// while the address is edited.
    public private(set) var formShown = false
    /// The lookup found no server named for the domain, so the fields hold a guess, or nothing.
    public var discoveryFailed: Bool {
        hasLookedUp && (discovered?.isGuessed ?? true)
    }
    public private(set) var isDiscovering = false
    public private(set) var isConnecting = false
    /// The servers outside the address's domain the engine asked the owner about (`owner_choice`).
    private var askedHosts: [String] = []
    /// What the owner said yes to. Observed: the form redraws when the owner says yes (#57).
    private(set) var confirmedHosts: Set<String> = []
    /// The calendars' and contacts' addresses the lookup found, so an address outside the domain
    /// is asked about while its field names it.
    private var foundCalDAV: String?
    private var foundCardDAV: String?
    /// The hosts the lookup said are outside the address's domain, lower-cased.
    private var foundOutside: Set<String> = []
    /// The user name `discover()` filled in, so an edit of the address can take it back (one typed stays).
    private var autoFilledUser: String?

    @ObservationIgnored private let app: AppModel?
    /// The CardDAV address for contacts. Switched off, or a found one blanked, the side is added off,
    /// so none is looked for later; switched on and blank with nothing found, the engine looks for
    /// one. An address appearing in an empty field switches contacts on.
    public var cardDAV = "" {
        didSet { if oldValue.isEmpty, !cardDAV.isEmpty { contactsOn = true } }
    }
    /// The CalDAV address for calendars, kept the same way as `cardDAV`.
    public var calDAV = "" {
        didSet { if oldValue.isEmpty, !calDAV.isEmpty { calendarOn = true } }
    }
    /// The Contacts switch; off keeps the address. On once the lookup finds an address.
    public var contactsOn = false
    /// The Calendar switch, the same way.
    public var calendarOn = false

    public init(app: AppModel) {
        self.app = app
    }

    /// The lower-case domain of the address, when it has one.
    public var domain: String? { Self.domain(of: email) }

    /// The build's providers are offered: only once an address no provider claims was looked up
    /// and no servers were found for it.
    public var offersProviders: Bool {
        discoveryFailed && !(app?.modules.providers.isEmpty ?? true)
    }

    /// Continue: the sign-in of the provider that claims the address, with the address, or else
    /// the owner's own server's lookup (`discover`). The account the sign-in gave; nil when the
    /// form for the own server is shown instead. A sign-in that ends without an account throws,
    /// and nothing more is offered for it.
    public func proceed() async throws(ProviderSignInError) -> EngineAccount? {
        guard isAddressValid, let app else { return nil }
        let address = email.trimmingCharacters(in: .whitespaces)
        let claimed = await app.setup.provider(claiming: address)
        guard !Task.isCancelled else { return nil }
        if let claimed {
            switch claimed.signIn {
            case .browser:
                return try await app.setup.signIn(email: address, provider: claimed.id)
            case .appPassword(let help):
                await discover()
                appPassword = help
                appPasswordProvider = claimed.id
                return nil
            }
        }
        await discover()
        return nil
    }

    /// One of the offered providers' sign-in, with the address typed.
    public func signIn(with provider: any AccountProvider) async throws(ProviderSignInError) -> EngineAccount {
        guard let app else { throw .failed(L10n.string("Outwright couldn't sign in, and nothing was changed.")) }
        return try await app.setup.signIn(email: email.trimmingCharacters(in: .whitespaces), provider: provider.id)
    }

    public var isAddressValid: Bool {
        guard let atSign = email.lastIndex(of: "@") else { return false }
        return atSign != email.startIndex && domain != nil && !email.contains(where: \.isWhitespace)
    }

    /// Looks the domain's servers up through the engine (only the domain is looked up) and fills
    /// them in.
    public func discover() async {
        guard isAddressValid, let app else { return }
        let address = email.trimmingCharacters(in: .whitespaces)
        isDiscovering = true
        let found = await app.onEngine { client throws(ClientError) in
            try await client.discoverServers(email: address)
        }
        isDiscovering = false
        discovered = found
        if let found {
            imap = found.imap
            smtp = found.smtp
            foundOutside = Set(found.outside.map { Self.trimmedHost($0) })
            foundCalDAV = found.calDAV
            foundCardDAV = found.cardDAV
            if let calDAV = found.calDAV { self.calDAV = calDAV }
            if let cardDAV = found.cardDAV { self.cardDAV = cardDAV }
            // An address the domain's mail exchangers give to a provider (Google Workspace).
            if let provider = app.modules.providers.first(where: { $0.id == found.provider }),
                case .appPassword(let help) = provider.signIn {
                appPassword = help
                appPasswordProvider = provider.id
            }
        }
        if user.isEmpty {
            user = address
            autoFilledUser = user
        }
        // A lookup that was cancelled for the next one leaves the form to it.
        if !Task.isCancelled {
            hasLookedUp = true
            formShown = true
        }
    }

    /// The hosts outside the address's domain the password would go to and the owner has not said
    /// yes to: those the lookup found that are still in use (a mail server by its host alone, as a
    /// changed port or encryption still sends the password there; a switched-off address is not
    /// asked), and those the engine asked about.
    public var hostsToConfirm: [String] {
        var used: [String] = []
        if let discovered {
            for (current, found) in [(imap, discovered.imap), (smtp, discovered.smtp)] {
                if let current, Self.sameHost(current.host, found.host) { used.append(Self.trimmedHost(found.host)) }
            }
        }
        if calendarOn, let host = Self.sameHostOf(foundCalDAV, calDAV) { used.append(host) }
        if contactsOn, let host = Self.sameHostOf(foundCardDAV, cardDAV) { used.append(host) }
        var seen = Set<String>()
        let outside = used.filter { foundOutside.contains($0) } + askedHosts.map { Self.trimmedHost($0) }
        return outside.filter { !confirmedHosts.contains($0) && seen.insert($0).inserted }
    }

    /// Something the password would go to outside the domain waits for the owner's yes.
    public var needsServerConfirmation: Bool { !hostsToConfirm.isEmpty }

    /// The owner said yes to sending the password to the hosts shown.
    public func confirmServers() {
        confirmedHosts.formUnion(hostsToConfirm)
    }

    /// Adds the account on the engine, which signs in to IMAP and SMTP first and keeps nothing
    /// unless both take the password. What the lookup found outside the domain throws
    /// `serversNotConfirmed` (the hosts in `hostsToConfirm`) before anything goes to the engine,
    /// until the owner says yes (`confirmServers`); servers left as found are found again by the
    /// engine, which asks about any other outside host the same way, and the add is then made with
    /// the yes. The calendars' and contacts' addresses go as the form has them; a side switched
    /// off, or whose found address was blanked, is added off. Servers that sign in on their own page are signed
    /// in to there instead, once the same question is settled.
    public func connect() async throws(AddAccountError) -> EngineAccount {
        // A provider's servers are the engine's; the own server's are the form's. A server that
        // signs in on its own page takes no password.
        guard isAddressValid,
            usesBrowser || !typedPassword.isEmpty && (appPassword != nil || Self.serversFilled(imap, smtp))
        else { throw .incomplete }
        guard let app else { throw .notAdded }
        let address = email.trimmingCharacters(in: .whitespaces)
        guard !app.heldAccounts.contains(where: { $0.address.lowercased() == address.lowercased() }) else {
            throw .alreadyAdded
        }
        guard !needsServerConfirmation else { throw .serversNotConfirmed }
        let addition = formAddition(address)
        if usesBrowser { return try await signInOnServersPage(app, address, addition) }
        let chosen = !confirmedHosts.isEmpty
        isConnecting = true
        defer { isConnecting = false }
        let added = await app.onEngineResult { client throws(ClientError) in
            try await client.addAccount(addition, chosen: chosen)
        }
        let account: EngineAccount
        switch added {
        case .success(let made):
            account = made
        case .failure(let error):
            if let consent = AccountAddConsent(error) {
                askedHosts = consent.hosts
                throw .serversNotConfirmed
            }
            let failed = Self.addError(error)
            refusedText = failed == .refused ? appPassword?.refused : nil
            throw failed
        }
        password = ""
        providerPassword = ""
        return account
    }

    /// The account as the form holds it, for `accounts.add` (and its servers and sides for
    /// `accounts.signin`).
    private func formAddition(_ address: String) -> AccountAddition {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let trimmedUser = user.trimmingCharacters(in: .whitespaces)
        // Both as found: the engine finds them again; one the owner changed: both as the form has them.
        // A provider's servers are the engine's.
        let imapFound = imap.map { Self.isFound($0, discovered?.imap) } ?? false
        let smtpFound = smtp.map { Self.isFound($0, discovered?.smtp) } ?? false
        let asFound = appPassword != nil || imapFound && smtpFound
        // An offered provider's step: the address, the app password and the provider's calendars
        // and contacts (the engine's); nothing of the own server's form below it.
        let own = !isOnOfferedProvider
        return AccountAddition(
            email: address, password: typedPassword, senderName: trimmedName,
            user: !own || trimmedUser.lowercased() == address.lowercased() ? "" : trimmedUser,
            imap: asFound ? nil : imap, smtp: asFound ? nil : smtp,
            calDAV: own ? keptAddress(calDAV, on: calendarOn, found: foundCalDAV) : nil,
            cardDAV: own ? keptAddress(cardDAV, on: contactsOn, found: foundCardDAV) : nil,
            calendars: !own || Self.isOn(calendarOn, calDAV, foundCalDAV),
            contacts: !own || Self.isOn(contactsOn, cardDAV, foundCardDAV), provider: appPasswordProvider)
    }

    /// Signs in on the own server's page in the browser (`accounts.signin` with the standard
    /// provider), with the servers and sides the form holds, as `accounts.add` would take them;
    /// the engine keeps the account only once the sign-in has worked. The user name is the
    /// server's, so only the name typed goes with it.
    private func signInOnServersPage(_ app: AppModel, _ address: String, _ form: AccountAddition)
        async throws(AddAccountError) -> EngineAccount {
        isConnecting = true
        defer { isConnecting = false }
        let account: EngineAccount
        do throws(ProviderSignInError) {
            account = try await app.setup.signIn(email: address, provider: AppModel.standard, servers: form)
        } catch {
            throw .signIn(error)
        }
        // The name typed goes with it; the account stands whether or not it was kept.
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        if !trimmedName.isEmpty {
            try? await app.settings.updateAccount(account.id, AccountNames(senderName: trimmedName))
        }
        return account
    }

    /// The address to give: none when blank, and none when switched off on a host outside the
    /// domain the owner never allowed (turned on later, it is looked for again and asked about).
    private func keptAddress(_ field: String, on switchedOn: Bool, found: String?) -> String? {
        guard let typed = Self.trimmed(field) else { return nil }
        if !switchedOn, let host = Self.sameHostOf(found, typed), foundOutside.contains(host),
            !confirmedHosts.contains(host) {
            return nil
        }
        return typed
    }
}

/// An offered provider chosen, and going back from it.
extension AddAccountModel {
    /// One of the offered providers chosen for an address whose servers were not found: one that
    /// signs in with an app password is asked on a step of its own, its servers, calendars and
    /// contacts the engine's.
    public func choose(_ provider: any AccountProvider) {
        guard case .appPassword(let help) = provider.signIn else { return }
        appPassword = help
        appPasswordProvider = provider.id
        isOnOfferedProvider = true
    }

    /// Back from an offered provider's step: the own server's form, untouched by the step.
    public func leaveOfferedProvider() {
        guard isOnOfferedProvider else { return }
        appPassword = nil
        appPasswordProvider = nil
        refusedText = nil
        isOnOfferedProvider = false
        providerPassword = ""
    }
}
