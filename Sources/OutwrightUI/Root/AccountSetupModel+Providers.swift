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
    /// already being listed.
    func signIn(email: String, provider: String) async throws(ProviderSignInError) -> EngineAccount {
        signingInProviders.insert(provider)
        defer { signingInProviders.remove(provider) }
        // A task of its own, so closing the sheet cancels the engine's sign-in (`cancelSignIn`).
        let task = Task { [weak self] () -> Result<EngineAccount, ClientError> in
            guard let self else { return .failure(.closed) }
            return await onEngineResult { client throws(ClientError) in
                try await client.signIn(email: email, provider: provider)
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
            throw task.isCancelled ? .cancelled : Self.signInError(error)
        }
    }

    /// The owner closed the sign-in sheet: the engine's sign-in ends now, rather than wait out its
    /// five minutes for a redirect that will not come.
    public func cancelSignIn() {
        signInTask?.cancel()
    }

    /// A failed sign-in in the owner's words; a cancelled one says nothing. The engine's reason
    /// (its payload's `reason`) tells apart what the owner can do about it.
    static func signInError(_ error: ClientError) -> ProviderSignInError {
        guard case .engine(let code, _, let payload) = error else {
            return .failed(L10n.string("Outwright couldn't sign in. Try again."))
        }
        if let reason = payload?["reason"]?.string, let text = signInReasons[reason] {
            return .failed(L10n.string(text))
        }
        switch code {
        case "cancelled": return .cancelled
        case "declined": return .failed(L10n.string(signInReasons["declined"] ?? ""))
        case "refused": return .failed(L10n.string(signInReasons["other_account"] ?? ""))
        case "resolve_failed": return .failed(L10n.string("This address can't be signed in to here."))
        default: return .failed(L10n.string("Outwright couldn't sign in. Try again."))
        }
    }

    /// What the owner is told for each reason the engine gives a failed sign-in.
    static let signInReasons: [String: String] = [
        "declined": "You declined Outwright's access to the account.",
        "needs_approval": "Your organisation must approve Outwright first.",
        "unreachable": "Can't reach the sign-in. Check the connection and try again.",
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
            provider(of: found)?.signIn == .browser
        else {
            return false
        }
        if found.sync.state == .signInNeeded { return true }
        return app.syncProblems.contains { $0.id == account && $0.problem == .signInAgain }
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
