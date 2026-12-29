// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
import OutwrightClient
import SwiftUI

/// The row on an account's page that opens the list of its blocked senders.
struct BlockedSendersLink: View {
    let app: AppModel
    let account: String

    var body: some View {
        PageLink {
            BlockedSendersView(app: app, account: account)
        } label: {
            Text(ui: "Blocked senders")
        }
        .accessibilityIdentifier("settings.blockedSenders")
    }
}

/// The blocked senders, one section per account that has any, each with Unblock; a sender is
/// blocked from one of their messages.
struct BlockedSendersView: View {
    @State private var model: BlockedSendersModel

    init(app: AppModel, account: String? = nil) {
        _model = State(initialValue: BlockedSendersModel(app: app, account: account))
    }

    var body: some View {
        Form {
            if model.sections.isEmpty && model.failure != .load {
                Section { Text(ui: "No blocked senders.").foregroundStyle(Theme.secondaryText) }
            }
            ForEach(model.sections) { section in
                Section {
                    ForEach(section.senders) { sender in
                        HStack {
                            Text(verbatim: sender.address)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                Task { await model.unblock(sender) }
                            } label: {
                                Text(ui: "Unblock")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("blockedSenders.unblock.\(sender.address)")
                        }
                    }
                } header: {
                    Text(verbatim: section.title)
                }
            }
            switch model.failure {
            case .load:
                Section { Text(ui: "The list couldn't be read. Try again.").foregroundStyle(.red) }
            case .unblock:
                Section { Text(ui: "The block couldn't be lifted. Try again.").foregroundStyle(.red) }
            case nil:
                EmptyView()
            }
        }
        .navigationTitle(Text(ui: "Blocked senders"))
        .inlineNavigationTitle()
        .task { await model.load() }
    }
}

/// What went wrong with the list: reading it, or lifting a block.
enum BlockedSendersFailure: Equatable, Sendable {
    case load, unblock
}

/// One account's blocked senders, titled by its address.
struct BlockedSendersSection: Identifiable, Equatable {
    let account: String
    let title: String
    let senders: [BlockedSender]
    var id: String { account }
}

/// The list in Settings of the senders blocked on each account, as the engine keeps it, and
/// lifting a block.
@Observable @MainActor
final class BlockedSendersModel {
    @ObservationIgnored private let app: AppModel
    /// Only this account's blocked senders; nil for every account's.
    @ObservationIgnored private let account: String?
    private(set) var senders: [BlockedSender] = []
    /// What the last read or Unblock could not do; nil when it was done.
    private(set) var failure: BlockedSendersFailure?

    init(app: AppModel, account: String? = nil) {
        self.app = app
        self.account = account
        followChanges()
    }

    /// The engine told the list changed behind the owner (`AppModel.blockedSendersChanges`): it is
    /// read again.
    private func followChanges() {
        _ = withObservationTracking {
            app.blockedSendersChanges
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                followChanges()
                await load()
            }
        }
    }

    /// One section per account with blocked senders, in the accounts' order (an account the app
    /// does not know yet last, by its id), each sender by address. An account turned off on this
    /// device is still one of them: its senders stay blocked.
    var sections: [BlockedSendersSection] {
        let accounts = app.heldAccounts
        let byAccount = Dictionary(grouping: senders.filter { account == nil || $0.account == account }, by: \.account)
        let order = accounts.map(\.id).filter { byAccount[$0] != nil }
            + byAccount.keys.filter { id in !accounts.contains { $0.id == id } }.sorted()
        return order.map { id in
            BlockedSendersSection(
                account: id, title: accounts.first { $0.id == id }?.address ?? id,
                senders: (byAccount[id] ?? []).sorted { $0.address < $1.address })
        }
    }

    func load() async {
        let list = await app.onEngine { client throws(ClientError) in try await client.blockedSenders() }
        failure = list == nil ? .load : nil
        if let list { senders = list }
    }

    /// Takes the row away at once; it comes back where it was when the engine refuses.
    func unblock(_ sender: BlockedSender) async {
        guard let index = senders.firstIndex(of: sender) else { return }
        senders.remove(at: index)
        let done = await app.onEngine { client throws(ClientError) in
            try await client.unblock(account: sender.account, address: sender.address)
            return true
        }
        failure = done == nil ? .unblock : nil
        if done == nil, !senders.contains(sender) { senders.insert(sender, at: min(index, senders.count)) }
    }
}
