// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// A provider as the interface sees it: its place in Add account and over its accounts' Sign in
/// again. A build's composition registers its providers (`Modules.providers`); the interface asks
/// them and never names one. Signing in, a new account or one again, is the engine's
/// (`accounts.signin` with the provider's `id`), and whose an address is the engine says
/// (`accounts.provider`). Texts come already in the interface's language.
@MainActor
public protocol AccountProvider {
    /// The engine's name of the provider (`microsoft`), as its accounts carry it.
    var id: String { get }
    /// The Add account button.
    var addTitle: String { get }
    /// What the first run's welcome says the app works with; nil: this provider says nothing there.
    var welcomeLine: String? { get }
    /// Under the button, if anything.
    var addNote: String? { get }
    /// The button's accessibility identifier, for the end-to-end tests.
    var addIdentifier: String { get }
    /// The header over Sign in again in an account's settings.
    var signInHeader: String { get }
    /// How its accounts sign in: in the browser, or with an app password the owner makes.
    var signIn: ProviderSignIn { get }
}

extension AccountProvider {
    public var welcomeLine: String? { nil }
    /// In the browser, unless the provider says otherwise.
    public var signIn: ProviderSignIn { .browser }
}

/// How a provider's accounts sign in.
public enum ProviderSignIn: Equatable, Sendable {
    /// On the provider's own page in the browser (`accounts.signin`).
    case browser
    /// With an app password the owner makes at the provider, typed in Add account like any
    /// password (`accounts.add`), the servers the engine's.
    case appPassword(AppPasswordSignIn)
}

/// What Add account says for a provider whose accounts sign in with an app password, in the
/// interface's language.
public struct AppPasswordSignIn: Equatable, Sendable {
    /// The password field's title.
    public var fieldTitle: String
    /// Under the field: what an app password is and where it is made.
    public var note: String
    /// The link to the provider's page for making one, and the page.
    public var linkTitle: String
    public var page: URL
    /// Said when the provider's servers refused the password.
    public var refused: String
    /// Step by step how to make one, shown on its own sheet; none when the note says enough.
    public var help: AppPasswordHelp?

    public init(
        fieldTitle: String, note: String, linkTitle: String, page: URL, refused: String,
        help: AppPasswordHelp? = nil
    ) {
        self.fieldTitle = fieldTitle
        self.note = note
        self.linkTitle = linkTitle
        self.page = page
        self.refused = refused
        self.help = help
    }
}

/// How to make an app password at a provider, step by step, in the interface's language.
public struct AppPasswordHelp: Equatable, Sendable {
    /// The button that opens the help.
    public var buttonTitle: String
    /// The help's title.
    public var title: String
    /// The steps, in order.
    public var steps: [AppPasswordStep]
    /// Under the steps: when it doesn't work.
    public var footnote: String?

    public init(buttonTitle: String, title: String, steps: [AppPasswordStep], footnote: String? = nil) {
        self.buttonTitle = buttonTitle
        self.title = title
        self.steps = steps
        self.footnote = footnote
    }
}

/// One step of making an app password, with a link straight to the provider's page for it.
public struct AppPasswordStep: Equatable, Sendable {
    public var text: String
    /// The link's title and the page it opens.
    public var linkTitle: String?
    public var page: URL?

    public init(_ text: String, linkTitle: String? = nil, page: URL? = nil) {
        self.text = text
        self.linkTitle = linkTitle
        self.page = page
    }
}

/// Why a provider's sign-in did not end in an account.
public enum ProviderSignInError: Error, Equatable, Sendable {
    /// The owner closed the page: nothing to say.
    case cancelled
    /// What to tell the owner, in the interface's language.
    case failed(String)
}
