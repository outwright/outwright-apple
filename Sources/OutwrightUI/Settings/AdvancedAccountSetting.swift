// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import OutwrightClient
public import SwiftUI

/// An advanced setting a build's module offers per account, joined at app start: Settings › Advanced
/// lists the accounts any of them is offered for, and an account opens a page with each one's rows.
/// The shared code shows them and never names the module.
@MainActor public protocol AdvancedAccountSetting: AnyObject {
    /// Whether the account can have it at all.
    func offers(_ account: EngineAccount) -> Bool
    /// Its rows on the account's Advanced page.
    func section(for account: EngineAccount) -> AnyView
}

/// The accounts Settings › Advanced lists: those held and on here for which any setting is offered,
/// in the accounts' order.
@MainActor enum AdvancedAccounts {
    static func listed(_ accounts: [EngineAccount], settings: [any AdvancedAccountSetting]) -> [EngineAccount] {
        accounts.filter { account in !account.off && settings.contains { $0.offers(account) } }
    }
}

/// Advanced: each account any advanced setting is offered for, opening its page.
struct AdvancedPartRows: View {
    let app: AppModel

    var body: some View {
        let accounts = AdvancedAccounts.listed(app.heldAccounts, settings: app.modules.advancedAccountSettings)
        if !accounts.isEmpty {
            Section {
                ForEach(accounts) { account in
                    PageLink {
                        AccountAdvancedView(app: app, account: account)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.name)
                            Text(account.address)
                                .font(.subheadline)
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .accessibilityIdentifier("settings.advanced.\(account.address)")
                }
            } footer: {
                Text(ui: "Settings for experienced users, for one account at a time.")
            }
        }
    }
}

/// One account's advanced settings: the rows of each setting offered for it.
struct AccountAdvancedView: View {
    let app: AppModel
    let account: EngineAccount

    var body: some View {
        Form {
            ForEach(Array(app.modules.advancedAccountSettings.enumerated()), id: \.offset) { _, setting in
                if setting.offers(account) {
                    setting.section(for: account)
                }
            }
        }
        .navigationTitle(Text(verbatim: account.name))
        .inlineNavigationTitle()
    }
}
