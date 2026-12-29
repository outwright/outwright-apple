// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// An account's Folders section on its page (L143): a row that opens its folders, the same on the
/// phone and the Mac.
struct FolderSyncSection: View {
    let app: AppModel
    let account: String

    var body: some View {
        Section {
            PageLink {
                FolderSyncList(app: app, account: account, title: title)
            } label: {
                Text(ui: "Folders")
            }
            .accessibilityIdentifier("settings.sync.folders.\(address)")
        } footer: {
            Text(
                ui: """
                    Choose how each folder is kept up to date, and which folders alert you to new mail \
                    as the Inbox does.
                    """)
        }
    }

    private var held: EngineAccount? { app.heldAccounts.first { $0.id == account } }
    private var title: String { held?.name ?? "" }
    private var address: String { held?.address ?? account }
}

/// An account's folders, each with how it is synced and whether its new mail alerts.
struct FolderSyncList: View {
    let app: AppModel
    let title: String
    @State private var model: FolderSyncModel

    init(app: AppModel, account: String, title: String) {
        self.app = app
        self.title = title
        _model = State(initialValue: FolderSyncModel(app: app, account: account))
    }

    var body: some View {
        Form {
            Section {
                ForEach(model.rows) { row in
                    FolderSyncRow(row: row, notSaved: model.notSaved.contains(row.id)) { mode in
                        Task { await model.set(row.id, mode: mode) }
                    } alerts: { alerts in
                        Task { await model.set(row.id, alerts: alerts) }
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if model.tooManyAlerts {
                        Text(ui: "Up to 10 folders besides the Inbox can alert you.").foregroundStyle(Theme.delete)
                    }
                    if model.pushCoversInboxOnly {
                        Text(
                            ui: """
                                This account's server pushes new mail in the Inbox only. Other folders alert you \
                                when Outwright next checks for mail.
                                """)
                    }
                }
            }
        }
        .navigationTitle(Text(verbatim: title))
        .inlineNavigationTitle()
        // Read again each time the engine answers again, as the sync settings are.
        .task(id: app.engineAnswers) { await model.load() }
    }
}

/// One folder: its name under its parent, how it is synced and whether it alerts. The Inbox is
/// always kept up to date and always alerts. A folder that is not synced cannot alert. Each is a
/// row of its own: in one row, a press on the switch would open the Sync menu, the row's first
/// control.
private struct FolderSyncRow: View {
    let row: FolderSyncModel.Row
    let notSaved: Bool
    let mode: (MailFolderSync) -> Void
    let alerts: (Bool) -> Void

    var body: some View {
        let indent = CGFloat(min(row.depth, 6)) * 16
        Text(verbatim: row.folder.name)
            .font(.body.weight(.medium))
            .padding(.leading, indent)
            .listRowSeparator(.hidden, edges: .bottom)
        Picker(selection: Binding {
            row.folder.sync ?? .onOpen
        } set: { mode($0) }) {
            ForEach(MailFolderSync.allCases, id: \.self) { choice in
                choice.text.tag(choice)
            }
        } label: {
            Text(ui: "Sync")
        }
        .disabled(row.isFixed)
        .accessibilityIdentifier("settings.sync.folder.mode.\(row.folder.path)")
        .padding(.leading, indent)
        .listRowSeparator(.hidden)
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding {
                row.folder.alerts
            } set: { alerts($0) }) {
                Text(ui: "Alert on new mail")
            }
            .disabled(row.isFixed || row.folder.sync == MailFolderSync.none)
            .accessibilityIdentifier("settings.sync.folder.alerts.\(row.folder.path)")
            if notSaved {
                Text(ui: "Could not be saved").font(.footnote).foregroundStyle(Theme.delete)
            }
        }
        .padding(.leading, indent)
        .listRowSeparator(.hidden, edges: .top)
    }
}

extension MailFolderSync {
    /// The mode in the owner's language.
    var text: Text {
        switch self {
        case .kept: Text(ui: "Kept up to date")
        case .onOpen: Text(ui: "When opened")
        case .none: Text(ui: "Not synced")
        }
    }
}
