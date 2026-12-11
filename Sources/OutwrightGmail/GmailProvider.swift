// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import OutwrightUI

/// Gmail and Google Workspace as Add account offers them: the address is Gmail's by the engine's
/// word (its domain, or where the domain's mail goes), and the account signs in with an app
/// password the owner makes at Google; its servers are the engine's.
public struct GmailProvider: AccountProvider {
    /// Google's page for making an app password.
    static let appPasswordPage = URL(string: "https://myaccount.google.com/apppasswords")
    /// Google's page for turning on 2-Step Verification, which app passwords need.
    static let twoStepPage = URL(string: "https://myaccount.google.com/signinoptions/twosv")

    /// Said when Google refused the app password.
    private static let refusedKey =
        "Google refused the app password. Make a new one and paste it here; your Google password won't work."

    public init() {}

    /// The engine's name of the provider.
    public nonisolated var id: String { "gmail" }
    public var addTitle: String { GmailText.string("Gmail or Google Workspace") }
    public var addNote: String? { GmailText.string("Signs in with an app password made at Google.") }
    public var addIdentifier: String { "addAccount.gmail" }
    public var signInHeader: String { GmailText.string("App password") }

    public var signIn: ProviderSignIn {
        guard let page = Self.appPasswordPage else { return .browser }
        return .appPassword(
            AppPasswordSignIn(
                fieldTitle: GmailText.string("App password"),
                note: GmailText.string("Make one on Google's App passwords page; it needs 2-Step Verification."),
                linkTitle: GmailText.string("Open App passwords"), page: page,
                refused: GmailText.string(Self.refusedKey), help: Self.help(page)))
    }

    /// How to make an app password at Google, a link straight to each page: Google's own settings
    /// don't list the App passwords page.
    private static func help(_ page: URL) -> AppPasswordHelp {
        AppPasswordHelp(
            buttonTitle: GmailText.string("How do I get an app password?"),
            title: GmailText.string("Make an app password"),
            steps: [
                AppPasswordStep(
                    GmailText.string(Self.twoStepKey),
                    linkTitle: GmailText.string("Open 2-Step Verification"), page: twoStepPage),
                AppPasswordStep(
                    GmailText.string("Open Google's App passwords page and sign in."),
                    linkTitle: GmailText.string("Open App passwords"), page: page),
                AppPasswordStep(GmailText.string("Type a name, such as Outwright, and tap Create.")),
                AppPasswordStep(GmailText.string(Self.copyKey)),
                AppPasswordStep(GmailText.string("Come back here and paste it into App password."))
            ],
            footnote: GmailText.string(Self.footnoteKey))
    }

    private static let twoStepKey =
        "Turn on 2-Step Verification for your Google account, if it isn't on already."
    private static let copyKey = "Copy the 16-character password Google shows. You won't see it again."

    /// Under the steps: who gets no app passwords.
    private static let footnoteKey =
        "A work or school account has app passwords only if its admin allows them. "
        + "An account with Advanced Protection can't use them."
}
