// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// The sync settings' sections (L142), the same on the phone and the Mac: how far back mail is
/// kept, and what is downloaded ahead and how much room it may take. Each row shows once the
/// engine has given its setting.
struct MailSyncSections: View {
    let app: AppModel
    /// The first section is headed "Mail sync"; off where the page is titled so already.
    let headed: Bool
    @State private var settings: MailSyncSettings

    init(app: AppModel, headed: Bool = true) {
        self.app = app
        self.headed = headed
        _settings = State(initialValue: MailSyncSettings(app: app))
    }

    /// The downloads' settings, whose refusal shows under their section.
    private static let downloads: [MailSyncSettings.Key] = [.fetchAhead, .onMobileData, .largestMessage, .space]

    var body: some View {
        Group {
            if settings.readFailed {
                Section {
                    Text(ui: "The list couldn't be read. Try again.").foregroundStyle(Theme.delete)
                } header: {
                    if headed { Text(ui: "Mail sync") }
                }
            }
            if let window = settings.select(.window) {
                Section {
                    picker(.window, window) { Text(ui: "Keep mail for the last") }
                        .accessibilityIdentifier("settings.sync.window")
                } header: {
                    if headed { Text(ui: "Mail sync") }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(
                            ui: """
                                Mail from this time is kept up to date on this device and ready to read. \
                                A longer time brings in older mail; a shorter one removes nothing. \
                                Older mail still comes when you scroll to it. The same for every account.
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
                    if let space = settings.select(.space) {
                        picker(.space, space) { Text(ui: "Space for downloaded mail") }
                            .disabled(!ahead)
                            .accessibilityIdentifier("settings.sync.space")
                    }
                } header: {
                    Text(ui: "Downloads")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(
                            ui: """
                                Mail is downloaded ahead so it opens at once. When the space is full, \
                                the oldest mail you have not opened lately is removed from this device \
                                to make room; nothing is removed from the server.
                                """)
                        if Self.downloads.contains(where: settings.notSaved) {
                            Text(ui: "Could not be saved").foregroundStyle(Theme.delete)
                        }
                    }
                }
            }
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

/// The sync settings on a page of their own, as the phone's Settings opens them.
struct MailSyncView: View {
    let app: AppModel

    var body: some View {
        Form {
            MailSyncSections(app: app, headed: false)
        }
        .navigationTitle(Text(ui: "Mail sync"))
        .inlineNavigationTitle()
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
