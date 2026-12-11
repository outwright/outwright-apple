// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI

/// What's new, as TestFlight shows a build's notes: per version its text as written, and
/// one button that closes it.
struct WhatsNewView: View {
    let screen: WhatsNewScreen
    /// On the Mac the sheet has a size of its own; on a phone or iPad it takes the form sheet's.
    var mac = false
    /// Closes it; nil where it is a page of Settings, left by going back.
    var done: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // A page of Settings has the title in its bar.
                    if done != nil { title }
                    switch screen {
                    case .notes(let list):
                        ForEach(list, id: \.name) { notes in
                            version(notes)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            if let done {
                Button(action: done) {
                    Text(ui: "Continue").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("whatsNew.continue")
                .padding(24)
            }
        }
        .frame(width: mac ? 480 : nil, height: mac ? 520 : nil)
    }

    private var title: some View {
        Text(ui: "What's New").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
    }

    private func version(_ notes: VersionNotes) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ui: "Version \(notes.name)").font(.headline).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("whatsNew.version.\(notes.name)")
            VStack(alignment: .leading, spacing: 8) { HelpBlocksView(blocks: notes.blocks) }
        }
    }
}

/// Puts What's new up over a root when the app has it for the owner (`UsageModel.considerWhatsNew`),
/// on the iPhone, the iPad and the Mac alike.
struct WhatsNewPresenting: ViewModifier {
    @Bindable var app: AppModel

    func body(content: Content) -> some View {
        content
            .onChange(of: app.usage.canPresentWhatsNew, initial: true) { _, _ in app.usage.considerWhatsNew() }
            .onChange(of: app.engineAccountsRead) { _, _ in app.usage.considerWhatsNew() }
            .onChange(of: app.engineAccounts.isEmpty) { _, _ in app.usage.considerWhatsNew() }
            .sheet(
                item: Binding(get: { app.usage.whatsNew }, set: { if $0 == nil { app.usage.whatsNewDismissed() } }),
                onDismiss: { app.openPending() },
                content: { screen in
                    WhatsNewView(screen: screen, mac: app.capabilities.windows, done: { app.usage.whatsNewDismissed() })
                        .sheetSize(.form)
                })
    }
}

extension View {
    /// What's new over this root (`WhatsNewPresenting`).
    func whatsNewSheet(_ app: AppModel) -> some View { modifier(WhatsNewPresenting(app: app)) }
}
