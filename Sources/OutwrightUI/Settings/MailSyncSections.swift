// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// An account's sync settings on its page (L142), the same on the phone and the Mac: how far back its
/// mail is kept, what is downloaded ahead, and its folders (L143). Each row shows once the engine has
/// given its setting. The space the downloads may take is the device's, in General.
struct MailSyncSections: View {
    let app: AppModel
    let account: String
    @State private var settings: MailSyncSettings

    init(app: AppModel, account: String) {
        self.app = app
        self.account = account
        _settings = State(initialValue: MailSyncSettings(app: app, account: account))
    }

    /// The downloads' settings, whose refusal shows under their section.
    private static let downloads: [MailSyncSettings.Key] = [.fetchAhead, .onMobileData, .largestMessage]

    var body: some View {
        Group {
            if settings.readFailed {
                Section {
                    Text(ui: "The list couldn't be read. Try again.").foregroundStyle(Theme.delete)
                } header: {
                    Text(ui: "Mail sync")
                }
            }
            if let window = settings.select(.window) {
                Section {
                    picker(.window, window) { Text(ui: "Keep mail for the last") }
                        .accessibilityIdentifier("settings.sync.window")
                } header: {
                    Text(ui: "Mail sync")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(
                            ui: """
                                Mail from this time is kept up to date on this device and ready to read. \
                                A longer time brings in older mail; a shorter one removes nothing. \
                                Older mail still comes when you scroll to it.
                                """)
                        if settings.notSaved(.window) {
                            Text(ui: "Could not be saved").foregroundStyle(Theme.delete)
                        }
                    }
                }
            }
            if let ahead = settings.toggle(.fetchAhead) {
                Section {
                    Toggle(isOn: toggle(.fetchAhead)) { Text(ui: "Download mail ahead") }
                        .accessibilityIdentifier("settings.sync.fetchAhead")
                    if settings.toggle(.onMobileData) != nil {
                        Toggle(isOn: toggle(.onMobileData)) { Text(ui: "Download ahead on mobile data") }
                            .disabled(!ahead)
                            .accessibilityIdentifier("settings.sync.mobileData")
                    }
                    if let largest = settings.select(.largestMessage) {
                        picker(.largestMessage, largest) { Text(ui: "Largest message to download ahead") }
                            .disabled(!ahead)
                            .accessibilityIdentifier("settings.sync.largestMessage")
                    }
                } header: {
                    Text(ui: "Downloads")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ui: "Mail is downloaded ahead so it opens at once.")
                        if Self.downloads.contains(where: settings.notSaved) {
                            Text(ui: "Could not be saved").foregroundStyle(Theme.delete)
                        }
                    }
                }
            }
            FolderSyncSection(app: app, account: account)
        }
        // Read again each time the engine answers again, so a page opened while it was starting or
        // suspended fills once it answers.
        .task(id: app.engineAnswers) { await settings.load() }
    }

    private func toggle(_ key: MailSyncSettings.Key) -> Binding<Bool> {
        Binding {
            settings.toggle(key) ?? false
        } set: { isOn in
            Task { await settings.set(key, to: isOn) }
        }
    }

    private func picker(
        _ key: MailSyncSettings.Key, _ select: MailSyncSettings.Select, label: () -> Text
    ) -> some View {
        Picker(selection: Binding {
            select.value
        } set: { value in
            Task { await settings.set(key, to: value) }
        }) {
            ForEach(select.choices) { choice in
                choice.amount.text.tag(choice.value)
            }
        } label: {
            label()
        }
    }
}

/// The space downloaded mail may take, one limit for the device: General's row.
struct DownloadSpaceSection: View {
    let app: AppModel
    @State private var settings: MailSyncSettings

    init(app: AppModel) {
        self.app = app
        _settings = State(initialValue: MailSyncSettings(app: app))
    }

    var body: some View {
        Group {
            if let space = settings.select(.space) {
                Section {
                    Picker(selection: Binding {
                        space.value
                    } set: { value in
                        Task { await settings.set(.space, to: value) }
                    }) {
                        ForEach(space.choices) { choice in
                            choice.amount.text.tag(choice.value)
                        }
                    } label: {
                        Text(ui: "Space for downloaded mail")
                    }
                    .accessibilityIdentifier("settings.sync.space")
                } footer: {
                    if settings.notSaved(.space) {
                        Text(ui: "Could not be saved").foregroundStyle(Theme.delete)
                    } else {
                        Text(
                            ui: """
                                When the space is full, the oldest mail you have not opened lately is removed \
                                from this device to make room; nothing is removed from the server.
                                """)
                    }
                }
            }
        }
        .task(id: app.engineAnswers) { await settings.load() }
    }
}

extension MailSyncSettings.Amount {
    /// The amount in the owner's language: "90 days", "1 year", "10 MB", "2 GB".
    var text: Text {
        switch self {
        case .days(let count): Text(ui: "\(count) days")
        case .years(let count): Text(ui: "\(count) years")
        case .megabytes(let count): Text(ui: "\(count) MB")
        case .gigabytes(let count): Text(ui: "\(count) GB")
        }
    }
}
