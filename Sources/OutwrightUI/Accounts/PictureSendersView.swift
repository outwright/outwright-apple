// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// The row in Settings' Mail section that opens the list of senders whose pictures are always
/// downloaded.
struct PictureSendersLink: View {
    let app: AppModel

    var body: some View {
        PageLink {
            PictureSendersView(app: app)
        } label: {
            Text(ui: "Always download pictures")
        }
        .accessibilityIdentifier("settings.pictureSenders")
    }
}

/// The senders and domains whose pictures are always downloaded, each with Remove; they are put
/// on the list from a message's pictures bar.
struct PictureSendersView: View {
    @State private var model: PictureSendersModel

    init(app: AppModel) {
        _model = State(initialValue: PictureSendersModel(app: app))
    }

    var body: some View {
        Form {
            Section {
                if model.senders.isEmpty && model.failure != .load {
                    Text(ui: "No senders yet.").foregroundStyle(Theme.secondaryText)
                }
                ForEach(model.senders) { entry in
                    let sender = entry.sender
                    HStack {
                        Text(verbatim: entry.shown)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(role: .destructive) {
                            Task { await model.remove(sender) }
                        } label: {
                            Image(systemName: Icons.remove)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.red)
                        .accessibilityLabel(Text(ui: "Remove"))
                        .accessibilityIdentifier("pictureSenders.remove.\(sender)")
                    }
                }
            } footer: {
                Text(ui: """
                    Pictures in mail from these senders and domains are downloaded when you open it, \
                    except in Junk, Deleted, Sent and Drafts. Add one from a message's pictures bar.
                    """)
            }
            switch model.failure {
            case .load:
                Section { Text(ui: "The list couldn't be read. Try again.").foregroundStyle(.red) }
            case .remove:
                Section { Text(ui: "The sender couldn't be removed. Try again.").foregroundStyle(.red) }
            case nil:
                EmptyView()
            }
        }
        .navigationTitle(Text(ui: "Always download pictures"))
        .inlineNavigationTitle()
        .task { await model.load() }
    }
}
