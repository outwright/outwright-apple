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
/// on the iPhone, the iPad and the Mac alike, and then a module's launch screen
/// (`UsageModel.considerLaunchPrompt`). Both go in the one sheet, so What's new hands over to the launch
/// screen as one sheet changing what it shows.
struct WhatsNewPresenting: ViewModifier {
    @Bindable var app: AppModel

    func body(content: Content) -> some View {
        content
            .onChange(of: app.usage.canPresentWhatsNew, initial: true) { _, _ in app.usage.considerWhatsNew() }
            .onChange(of: app.engineAccountsRead) { _, _ in app.usage.considerWhatsNew() }
            .onChange(of: app.heldAccounts.isEmpty) { _, _ in app.usage.considerWhatsNew() }
            .sheet(
                item: Binding(get: { LaunchSheet(app.usage) }, set: { if $0 == nil { closed() } }),
                onDismiss: { app.openPending() },
                content: { sheet in
                    switch sheet {
                    case .whatsNew(let screen):
                        WhatsNewView(
                            screen: screen, mac: app.capabilities.windows, done: { app.usage.whatsNewDismissed() })
                            .sheetSize(.form)
                    case .prompt(let id):
                        if let prompt = app.modules.launchPrompts.first(where: { $0.id == id }) {
                            prompt.content(app: app, close: { app.usage.launchPromptClosed() })
                                .interactiveDismissDisabled()
                                .sheetSize(.form)
                        }
                    }
                })
    }

    /// The system took the sheet down: What's new is done with; a launch screen, which closes only by its
    /// own buttons, is let go for this run.
    private func closed() {
        if app.usage.whatsNew != nil {
            app.usage.whatsNewDismissed()
        } else {
            app.usage.launchPromptClosed()
        }
    }
}

/// What the launch sheet shows: What's new, or a module's launch screen by its id.
enum LaunchSheet: Identifiable, Equatable {
    case whatsNew(WhatsNewScreen)
    case prompt(String)

    @MainActor init?(_ usage: UsageModel) {
        if let screen = usage.whatsNew {
            self = .whatsNew(screen)
        } else if let prompt = usage.launchPrompt {
            self = .prompt(prompt.id)
        } else {
            return nil
        }
    }

    var id: String {
        switch self {
        case .whatsNew(let screen): "whatsNew." + screen.id
        case .prompt(let id): "prompt." + id
        }
    }
}

extension View {
    /// What's new, then a module's launch screen, over this root (`WhatsNewPresenting`).
    func whatsNewSheet(_ app: AppModel) -> some View { modifier(WhatsNewPresenting(app: app)) }
}
