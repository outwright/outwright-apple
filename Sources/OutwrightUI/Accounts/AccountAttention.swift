// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import OutwrightClient
public import SwiftUI

/// Something wrong with an account that the owner should see wherever they are: on its avatar, in
/// the drawer, in Settings and as a banner on every tab.
public struct AttentionItem: Identifiable, Sendable, Hashable {
    /// Where a tap on the item goes.
    public enum Action: Sendable, Hashable {
        /// The account's settings, where the item is put right.
        case accountSettings
        /// The account's Drafts, where a message that wasn't sent waits.
        case drafts
        /// The provider's sign-in, once more.
        case signInAgain
        /// Nothing to put right: the owner has seen it, and it goes.
        case dismiss
        /// A page of its module's, opened where it was tapped: what was found, why it matters and how
        /// to put it right.
        case explain
    }

    /// Stable per source and kind, such as "openpgp.noKey"; the same for every account.
    public var id: String
    /// The engine's id of the account.
    public var account: String
    /// The account's extra sender address the item is about; nil: the account itself. Its
    /// `accountSettings` opens that address's page.
    public var address: String?
    /// Already in the interface's language.
    public var text: String
    public var action: Action

    public init(id: String, account: String, address: String? = nil, text: String, action: Action) {
        self.id = id
        self.account = account
        self.address = address
        self.text = text
        self.action = action
    }
}

/// What a module reports about accounts, joined to the shared code at app start
/// (`Modules.attention`). The shared code shows what it gives and never names the module.
@MainActor public protocol AccountAttention: AnyObject {
    func items(for accounts: [EngineAccount]) async -> [AttentionItem]
    /// The page an `explain` item of this module's opens; nil: not one of its items.
    func explanation(of item: AttentionItem) -> AnyView?
    /// Given once, before the module's first report: where the module tells, without a look, which of
    /// its items are put right (a page of its own found so); they go at once from what shows.
    func revisions(_ putRight: @escaping @MainActor (_ isPutRight: (AttentionItem) -> Bool) -> Void)
}

extension AccountAttention {
    public func explanation(of item: AttentionItem) -> AnyView? { nil }
    public func revisions(_ putRight: @escaping @MainActor (_ isPutRight: (AttentionItem) -> Bool) -> Void) {}
}

extension AttentionItem {
    /// A sync problem: Drafts for a message that wasn't sent, the sign-in for a lost one, else the
    /// account's settings; its text names the device the app runs on.
    init(_ problem: AccountProblem) {
        let action: Action =
            switch problem.problem {
            case .notSent: .drafts
            case .signInAgain, .signInFirst: .signInAgain
            default: .accountSettings
            }
        self.init(
            id: Self.id(for: problem.problem), account: problem.account, text: problem.problem.reason,
            action: action)
    }

    static func id(for problem: SyncProblem) -> String {
        "sync.\(problem)"
    }

    /// The question of an account whose contacts or calendar were found outside its domain, from
    /// its settings as the engine gives them (`accounts.get`).
    @MainActor static func davHosts(of account: EngineAccountDetails) -> [AttentionItem] {
        let domain = AddAccountModel.domain(of: account.address) ?? account.address
        var items: [AttentionItem] = []
        if account.contacts.via == "cardDAV", !account.contacts.isOff, let parked = account.contacts.waiting {
            let text = String(
                format: L10n.string("The contacts are at %@, not at %@."), AccountSettingsView.host(of: parked), domain)
            items.append(
                AttentionItem(id: "dav.contactsHost", account: account.id, text: text, action: .accountSettings))
        }
        if account.calendars.via == "calDAV", !account.calendars.isOff, let parked = account.calendars.waiting {
            let text = String(
                format: L10n.string("The calendar is at %@, not at %@."), AccountSettingsView.host(of: parked), domain)
            items.append(
                AttentionItem(id: "dav.calendarHost", account: account.id, text: text, action: .accountSettings))
        }
        return items
    }
}
