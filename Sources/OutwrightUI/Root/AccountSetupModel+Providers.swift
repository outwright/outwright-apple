// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

extension AppModel {
    /// The engine's name of an account that goes by the standards alone, the provider every build
    /// has.
    public static let standard = "standard"

    /// Whether `provider` is the standard one: by its name, by the id 0.2.3 kept for it, or by none.
    public static func isStandard(_ provider: String) -> Bool {
        provider == standard || provider == "own-server" || provider.isEmpty
    }

    /// How many colours accounts take in turn.
    public static var accountColors: Int { Theme.avatarColors.count }
}

/// The build's providers: what Add account offers, and who signs an account in again. Every
/// sign-in is the engine's, in the browser (`accounts.signin`).
extension AccountSetupModel {
    /// The build's provider that signs `address` in, by the engine's word (`accounts.provider`):
    /// in the browser or with an app password, as the provider says; nil for a standard
    /// account, a provider this build has no screens for, or an engine that does not answer.
    func provider(claiming address: String) async -> (any AccountProvider)? {
        let info = await onEngine { client throws(ClientError) in try await client.accountProvider(email: address) }
        guard let info, !AppModel.isStandard(info.provider) else { return nil }
        return app?.modules.providers.first { $0.id == info.provider }
    }

    /// Signs in with `provider` in the browser: a new account, or one signed in again (`email`
    /// fills in the page, and may be empty). Signing in again is told apart by the account
    /// already being listed. `servers` are a new own-server account's servers and sides as Add
    /// account's form holds them.
    func signIn(
        email: String, provider: String, servers: AccountAddition? = nil, isSwitch: Bool = false
    ) async throws(ProviderSignInError) -> EngineAccount {
        signingInProviders.insert(provider)
        defer { signingInProviders.remove(provider) }
        // A task of its own, so closing the sheet cancels the engine's sign-in (`cancelSignIn`).
        let task = Task { [weak self] () -> Result<EngineAccount, ClientError> in
            guard let self else { return .failure(.closed) }
            return await onEngineResult { client throws(ClientError) in
                try await client.signIn(email: email, provider: provider, servers: servers)
            }
        }
        signInTask = task
        let signedIn = await task.value
        if signInTask == task { signInTask = nil }
        // The redirect went to the engine: the sheet is closed here, however the sign-in ended.
        signInSheet?.close()
        switch signedIn {
        case .success(let account):
            return account
        case .failure(let error):
            // Closed by the owner: nothing to say.
            let told = await app?.modules.faults?.goes("signin.\(provider).registration") ?? false
            throw task.isCancelled ? .cancelled : Self.signInError(
                error, isSwitch: isSwitch, registrationTold: told)
        }
    }

    /// The owner closed the sign-in sheet: the engine's sign-in ends now, rather than wait out its
    /// five minutes for a redirect that will not come.
    public func cancelSignIn() {
        signInTask?.cancel()
    }

    /// A failed sign-in in the owner's words; a cancelled one says nothing. The engine's reason
    /// (its payload's `reason`) tells apart what the owner can do about it. A switch to the server's
    /// sign-in (`isSwitch`) that the server's error stopped says the password still works.
    static func signInError(
        _ error: ClientError, isSwitch: Bool = false, registrationTold: Bool = false
    ) -> ProviderSignInError {
        guard case .engine(let code, _, let payload) = error else {
            return .failed(L10n.string("Outwright couldn't sign in, and nothing was changed."))
        }
        if payload?["reason"]?.string == "not_granted" {
            return .failed(notGrantedText(payload?["not_granted"]))
        }
        if payload?["reason"]?.string == "server_error", isSwitch {
            // swiftlint:disable:next line_length
            return .failed(L10n.string("Your server's sign-in answered with an error, so nothing was changed. The account still signs in with its password. Whoever runs the server can look into it."))
        }
        let reason = payload?["reason"]?.string
        if reason == "registration" {
            // Our app registration is at fault: said so, and that we know only when the report goes.
            return .failed(L10n.string(registrationTold ? Self.registrationTold : Self.registrationUntold))
        }
        if let reason, let text = signInReasons[reason] {
            return .failed(L10n.string(text))
        }
        switch code {
        case "cancelled": return .cancelled
        case "declined": return .failed(L10n.string(signInReasons["declined"] ?? ""))
        case "refused": return .failed(L10n.string(signInReasons["other_account"] ?? ""))
        case "resolve_failed": return .failed(L10n.string("This address can't be signed in to here."))
        default: return .failed(L10n.string("Outwright couldn't sign in, and nothing was changed."))
        }
    }

    /// A switch to the own server's sign-in that granted less than the account uses: the sides not
    /// granted (`mail`, `calendars`, `contacts`) in the owner's words, and the password kept.
    private static func notGrantedText(_ sides: JSONValue?) -> String {
        var named: [String] = []
        if case .array(let items) = sides {
            for side in items.prefix(8) {
                guard let text = side.string.flatMap({ sideNames[$0] }) else { continue }
                let word = L10n.string(text)
                if !named.contains(word) { named.append(word) }
            }
        }
        if named.isEmpty { named = [L10n.string(sideNames["mail"] ?? "")] }
        let list = named.formatted(.list(type: .and))
        return String(format: L10n.string("Your server didn't give access to %@. Your password is kept."), list)
    }

    /// The account's sides as a sentence names them.
    static let sideNames: [String: String] = [
        "mail": "your mail", "calendars": "your calendars", "contacts": "your contacts"
    ]

    /// The fault is ours (our registration with the provider), and we have been told.
    static let registrationTold = "Outwright couldn't sign in because of a fault on our side, "
        + "and nothing was changed. We've been told and are fixing it."
    /// The same, when the report does not go to us.
    static let registrationUntold = "Outwright couldn't sign in because of a fault on our side, "
        + "and nothing was changed. Try again later."

    /// What the owner is told for each reason the engine gives a failed sign-in.
    static let signInReasons: [String: String] = [
        "declined": "You declined Outwright's access to the account.",
        "needs_approval": "Your organisation must approve Outwright first.",
        "unreachable": "Can't reach the sign-in. Check the connection and try again.",
        // swiftlint:disable:next line_length
        "server_error": "Your server's sign-in answered with an error, so nothing was changed. Whoever runs the server can look into it.",
        "no_address": "The sign-in didn't say which address signed in.",
        "already_added": DeviceKind.naming("This address is already on the phone."),
        "other_account": "That's another account. Sign in with this account's address; nothing was changed."
    ]

    /// The engine's account's provider is not in this build: it is kept, shown, and not synced.
    func isUnavailable(_ account: EngineAccount) -> Bool {
        guard let app else { return false }
        return !AppModel.isStandard(account.provider) && !app.modules.providers.contains { $0.id == account.provider }
    }

    /// The account's provider, when this build carries it.
    func provider(of account: EngineAccount) -> (any AccountProvider)? {
        app?.modules.providers.first { $0.id == account.provider }
    }

    /// The account's sign-in is gone and its provider can sign it in again in the browser (an app
    /// password is changed as any password is, in the account's settings).
    func needsSignInAgain(_ account: String) -> Bool {
        guard let app, let found = app.engineAccounts.first(where: { $0.id == account }),
            provider(of: found)?.signIn == .browser || signsInOnOwnServersPage(found)
        else {
            return false
        }
        if found.sync.state == .signInNeeded { return true }
        return app.syncProblems.contains {
            $0.id == account && ($0.problem == .signInAgain || $0.problem == .signInFirst)
        }
    }

    /// The sign-in the account needs is its first on this device.
    func signsInFirst(_ account: String) -> Bool {
        app?.syncProblems.contains { $0.id == account && $0.problem == .signInFirst } ?? false
    }

    /// An account on the owner's own server that signs in on its server's page (OAuth), as its
    /// settings say.
    func signsInOnOwnServersPage(_ account: EngineAccount) -> Bool {
        AppModel.isStandard(account.provider) && app?.accountDetails[account.id]?.signsInWithBrowser == true
    }

    /// Who signs the account in again in the browser: its provider in this build, or its own
    /// server for one that signs in on its page; nil for one that signs in with a password.
    func signInAgainProvider(of account: EngineAccount) -> String? {
        if provider(of: account) != nil { return account.provider }
        return signsInOnOwnServersPage(account) ? AppModel.standard : nil
    }

    /// A sign-in in the browser with the provider is under way.
    func isSigningIn(provider: String) -> Bool {
        signingInProviders.contains(provider)
    }
}

/// How the app reaches the system's sign-in sheet the engine opened: it closes the sheet once the
/// sign-in has answered (the redirect went to the engine's loopback listener, never to the sheet).
public struct SignInSheetControl: Sendable {
    public var close: @Sendable () -> Void

    public init(close: @escaping @Sendable () -> Void) {
        self.close = close
    }
}
