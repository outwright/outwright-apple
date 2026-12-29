// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Restoring a setup file: its passphrase, then what it holds, then what was added. The model is
/// made when the sheet appears and dismissed when it goes.
struct RestoreSetupView: View {
    let app: AppModel
    let url: URL
    @State private var model: SetupModel?

    var body: some View {
        NavigationStack {
            if let model {
                RestoreSetupFlow(app: app, model: model)
            } else {
                ProgressView()
            }
        }
        .interactiveDismissDisabled(model?.state == .restoring)
        .onAppear {
            guard model == nil, let model = app.setup.setupModel() else { return }
            self.model = model
            Task { await model.open(url) }
        }
        .onDisappear { model?.dismissed() }
        .countsAsSetup(app)
    }
}

/// The screens of a restore, one for each step.
private struct RestoreSetupFlow: View {
    let app: AppModel
    let model: SetupModel
    @State private var typed = ""
    @State private var suggestions: [String] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        content
            .navigationTitle(Text(ui: "Import"))
            .inlineNavigationTitle()
            .toolbar { toolbar }
            .setupQuestion(model)
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .idle, .opening:
            working(Text(ui: "Opening the file…"))
        case .entry(let problem):
            entry(problem)
        case .preview(let preview):
            previewForm(preview)
        case .restoring:
            working(Text(ui: "Importing…"))
        case .report(let report):
            SetupReportForm(report: report, source: .file)
                .setupActions { doneButton }
        case .unreadable:
            ContentUnavailableView {
                Label { Text(ui: "Can't open this file") } icon: { Image(systemName: Icons.warning) }
            } description: {
                Text(ui: "It isn't a setup file this version of Outwright reads, or it is damaged.")
            }
            .setupActions { doneButton }
        }
    }

    private var doneButton: some View {
        SetupActionButton(title: Text(ui: "Done")) { dismiss() }
            .accessibilityIdentifier("restore.done")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !isOver, model.state != .restoring {
            ToolbarItem(placement: .cancellationAction) {
                Button { dismiss() } label: { Text(ui: "Cancel") }
            }
        }
    }

    /// Nothing is left to do but close.
    private var isOver: Bool {
        switch model.state {
        case .report, .unreadable: true
        default: false
        }
    }

    private func working(_ text: Text) -> some View {
        VStack(spacing: 12) {
            ProgressView()
            text.foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: The passphrase

    private func entry(_ problem: RestoreState.EntryProblem?) -> some View {
        Form {
            Section {
                TextField(text: $typed) { Text(ui: "Passphrase") }
                    .passphraseEntry()
                    .onSubmit { open() }
                    .accessibilityIdentifier("restore.passphrase")
                    .task(id: typed) { suggestions = await model.suggestions(for: typed) }
                if !suggestions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(suggestions, id: \.self) { word in
                                Button {
                                    typed = SetupModel.completing(typed, with: word)
                                } label: {
                                    Text(verbatim: word)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                }
            } header: {
                Text(ui: "Passphrase")
            } footer: {
                switch problem {
                case .notTheWords:
                    Text(ui: "Type the passphrase the file was made with.").foregroundStyle(Theme.delete)
                case .wrongPassphrase:
                    Text(ui: "This passphrase doesn't open the file. Check it and try again.")
                        .foregroundStyle(Theme.delete)
                case nil:
                    Text(
                        ui: """
                            The passphrase the file was made with, or the words an earlier version showed when it \
                            made the file.
                            """)
                }
            }
            Section {
                Button { open() } label: { Text(ui: "Open") }
                    .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("restore.open")
            }
        }
    }

    private func open() {
        let words = typed
        Task { await model.enter(words) }
    }

    // MARK: What the file holds

    private func previewForm(_ preview: SetupPreview) -> some View {
        Form {
            made(preview)
            SetupItemSections(items: preview.items, choosing: model)
            if !preview.notInThisBuild.isEmpty {
                Section {
                    ForEach(Array(preview.notInThisBuild.enumerated()), id: \.offset) {
                        Text(verbatim: SetupRow.partName($0.element))
                    }
                } header: {
                    Text(ui: "Not in this version")
                } footer: {
                    Text(ui: "This version of Outwright doesn't read these parts of the file; they are left out.")
                }
            }
            if !preview.unreadable.isEmpty {
                Section {
                    ForEach(Array(preview.unreadable.enumerated()), id: \.offset) { Text(verbatim: $0.element) }
                } header: {
                    Text(ui: "Can't be read")
                } footer: {
                    Text(ui: "These parts of the file are damaged; they are left out and the rest is imported.")
                }
            }
        }
        .setupActions {
            SetupActionButton(title: Text(ui: "Import")) {
                Task { await restore() }
            }
            .accessibilityIdentifier("restore.restore")
        }
    }

    /// Where and when the file was made, and what happens to what the device has.
    private func made(_ preview: SetupPreview) -> some View {
        Section {
            LabeledContent {
                Text(verbatim: SetupTextCleaning.line(preview.device))
            } label: {
                Text(ui: "Made on")
            }
            if let created = preview.created {
                LabeledContent {
                    Text(created, format: .dateTime.day().month().year().hour().minute())
                } label: {
                    Text(ui: "Date")
                }
            }
        } footer: {
            Text(
                ui: """
                    What you already have on this device stays as it is. If something differs, you're asked \
                    about it after you tap Import.
                    """)
        }
    }

    private func restore() async {
        await model.restore()
        if case .report(let report) = model.state, report.changedAnything {
            await app.setup.restoredFromSetup()
        }
    }
}

/// What a restore added, filled in and left out, and what the owner still does: after a file and
/// after a setup received from another device.
struct SetupReportForm: View {
    /// Where what was restored came from: a file, or another device (by its name and when the setup was made
    /// there, when known).
    enum Source {
        case file
        case device(SetupOrigin?)
    }

    let report: SetupReport
    let source: Source
    /// What the report says first, when something matters more than what came; nil for nothing.
    var note: Text?
    /// What the report says first when all went as it should (the device now kept in sync); nil for
    /// nothing.
    var lead: Text?

    var body: some View {
        Form {
            if let note {
                Section {
                    Label { note } icon: { Image(systemName: Icons.warning) }
                        .accessibilityIdentifier("setup.reportNote")
                }
            } else if let lead {
                Section {
                    Label { lead } icon: { Image(systemName: Icons.succeeded) }
                        .accessibilityIdentifier("setup.reportLead")
                }
            }
            if case .device(let origin?) = source {
                Section {
                    LabeledContent {
                        Text(verbatim: SetupDevice.name(origin.device))
                    } label: {
                        Text(ui: "From")
                    }
                    if let created = origin.created {
                        LabeledContent {
                            Text(created, format: .dateTime.day().month().year().hour().minute())
                        } label: {
                            Text(ui: "Date")
                        }
                    }
                }
            }
            let added = report.added.filter { !report.signInAgain.contains($0) }
            if added.isEmpty && report.signInAgain.isEmpty && report.restored.isEmpty && report.replaced.isEmpty {
                Section {
                    Text(ui: "Nothing was added.")
                }
            } else if !added.isEmpty {
                Section {
                    rows(added)
                } header: {
                    Text(ui: "Added")
                }
            }
            if !report.restored.isEmpty {
                Section {
                    rows(report.restored)
                } header: {
                    Text(ui: "Filled in")
                } footer: {
                    switch source {
                    case .file:
                        Text(
                            ui: """
                                These were on this device without their password, key or address; it came from the \
                                file.
                                """)
                    case .device:
                        Text(
                            ui: """
                                These were on this device without their password, key or address; it came from your \
                                other device.
                                """)
                    }
                }
            }
            if !report.replaced.isEmpty {
                Section {
                    rows(report.replaced)
                } header: {
                    switch source {
                    case .file: Text(ui: "Replaced from the file")
                    case .device: Text(ui: "Replaced from your other device")
                    }
                }
            }
            if !report.keptHere.isEmpty {
                Section {
                    rows(report.keptHere)
                } header: {
                    Text(ui: "Only on this device")
                } footer: {
                    switch source {
                    case .file:
                        Text(
                            ui: """
                                The file doesn't have these keys. They're kept here so older mail still opens, but \
                                they're no longer in use.
                                """)
                    case .device:
                        Text(
                            ui: """
                                Your other device doesn't have these keys. They're kept here so older mail still \
                                opens, but they're no longer in use.
                                """)
                    }
                }
            }
            toDo(report)
            if !report.skipped.isEmpty {
                skipped(report.skipped)
            }
        }
    }

    /// What the owner still does for the accounts restored.
    @ViewBuilder private func toDo(_ report: SetupReport) -> some View {
        if !report.signInAgain.isEmpty {
            Section {
                rows(report.signInAgain)
            } header: {
                Text(ui: "Sign in")
            } footer: {
                Text(ui: "Their sign-in couldn't come along. Sign in from the account in Settings.")
            }
        }
        if !report.notificationsOff.isEmpty {
            Section {
                rows(report.notificationsOff)
            } header: {
                Text(ui: "Notifications off")
            } footer: {
                Text(ui: "Their notifications couldn't be turned on. Turn them on in Settings.")
            }
        }
        if !report.phoneContactsOff.isEmpty {
            Section {
                rows(report.phoneContactsOff)
            } header: {
                Text(uiNamingDevice: "Contacts not saved to iPhone")
            } footer: {
                Text(
                    uiNamingDevice: """
                        Outwright isn't allowed to use Contacts, so Save contacts to iPhone is off for these. \
                        Turn it on in the account's settings.
                        """)
            }
        }
    }

    private func rows(_ items: [SetupItem]) -> some View {
        ForEach(Array(SetupRow.rows(items).enumerated()), id: \.offset) { _, row in row.text }
    }

    private func skipped(_ skips: [SetupSkip]) -> some View {
        Section {
            ForEach(Array(SetupRow.skipRows(skips).enumerated()), id: \.offset) { _, skip in
                LabeledContent {
                    Self.reason(skip.reason)
                } label: {
                    skip.row.text
                }
            }
        } header: {
            Text(ui: "Not added")
        }
    }

    static func reason(_ reason: SetupSkipReason) -> Text {
        switch reason {
        case .alreadyHere: Text(ui: "Already here")
        case .notInThisBuild: Text(ui: "Not in this version")
        case .failed: Text(ui: "Couldn't be added")
        case .leftOff: Text(ui: "Not on this device")
        }
    }
}

extension View {
    /// The keyboard for typing the passphrase: no capitals, corrections or suggestions of its own.
    fileprivate func passphraseEntry() -> some View {
        #if os(iOS)
            self.textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        #else
            self.autocorrectionDisabled()
        #endif
    }
}
