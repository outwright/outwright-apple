// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// Back up, or move to another device as a file: what goes in, the unlock, then the passphrase and
/// the share sheet. The file is removed when the screen goes.
struct ExportSetupView: View {
    let app: AppModel
    let purpose: SetupPurpose
    @State private var model: SetupModel?
    @State private var made: Made?
    @State private var isWorking = false
    @State private var failed = false
    /// The owner's own passphrase, and it typed again; both empty to have six words made.
    @State private var own = ""
    @State private var again = ""
    @State private var weak = false
    /// Something in the setup can never go in a file: trying again would end the same.
    @State private var cannotBeMade = false
    @State private var copied = false
    /// The words are hidden whenever the app is not in front, so the app switcher's snapshot never holds them.
    @Environment(\.scenePhase) private var scenePhase
    /// How long a copied passphrase stays on the clipboard.
    static let clipboardLife: Duration = .seconds(120)
    /// The longest passphrase typed, in characters (the engine takes 1 KiB).
    static let longestPassphrase = 256

    struct Made {
        let url: URL
        let passphrase: SetupPassphrase
    }

    var body: some View {
        Form {
            if let made, let model {
                if made.passphrase.isChosen {
                    chosenNotice
                } else {
                    passphrase(made.passphrase, canCopy: model.canCopyPassphrase)
                }
                Section {
                    ShareLink(item: made.url) {
                        if purpose == .backup {
                            ModuleLabel("Save or send the file", systemImage: Icons.share)
                        } else {
                            ModuleLabel("Send the file", systemImage: Icons.share)
                        }
                    }
                    .accessibilityIdentifier("setup.share")
                } footer: {
                    if purpose == .backup {
                        Text(ui: "Save it in Files or iCloud Drive, or mail it to yourself.")
                    } else {
                        Text(ui: "AirDrop it to your other device, or save it where that device can open it.")
                    }
                }
                SetupItemSections(items: model.exported)
            } else {
                intro
            }
        }
        .navigationTitle(purpose == .backup ? Text(ui: "Back up") : Text(ui: "Move to another device"))
        .inlineNavigationTitle()
        .onAppear {
            guard model == nil, let model = app.setup.setupModel() else { return }
            self.model = model
            Task { await model.loadItems() }
        }
    }

    private var intro: some View {
        Group {
            Section {
                Label {
                    if purpose == .backup {
                        Text(ui: "What is listed below goes into one encrypted file to keep somewhere safe.")
                    } else {
                        Text(
                            ui: """
                                What is listed below goes into one encrypted file to open with Outwright on your \
                                other device.
                                """)
                    }
                } icon: {
                    Image(systemName: Icons.locked)
                }
            } footer: {
                Text(
                    ui: """
                        You unlock first. Then six words are shown, or the passphrase you chose is used: the file \
                        opens only with it.
                        """)
            }
            if let model { SetupItemSections(items: model.items) }
            Section {
                SecureField(text: $own) { Text(ui: "Your own passphrase") }
                    .textContentType(.newPassword)
                    .accessibilityIdentifier("setup.own")
                if !own.isEmpty {
                    SecureField(text: $again) { Text(ui: "Type it again") }
                        .textContentType(.newPassword)
                        .accessibilityIdentifier("setup.ownAgain")
                }
            } header: {
                Text(ui: "Passphrase")
            } footer: {
                if weak {
                    Text(
                        ui: """
                            That is too easy to guess, or empty. Use a longer phrase, or leave it empty to get \
                            six words.
                            """
                    )
                    .foregroundStyle(Theme.delete)
                } else if !own.isEmpty && again != own && !again.isEmpty {
                    Text(ui: "The two don't match.").foregroundStyle(Theme.delete)
                } else {
                    Text(
                        ui: """
                            Leave it empty and six words are made for you. A few ordinary words together is \
                            enough.
                            """)
                }
            }
            .onChange(of: own) {
                weak = false
                own = String(own.prefix(Self.longestPassphrase))
            }
            .onChange(of: again) { again = String(again.prefix(Self.longestPassphrase)) }
            Section {
                Button {
                    Task { await make() }
                } label: {
                    if isWorking {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(ui: "Making the file…")
                        }
                    } else {
                        Text(ui: "Make the file")
                    }
                }
                .disabled(isWorking || model == nil || cannotBeMade || (!own.isEmpty && again != own))
                .accessibilityIdentifier("setup.make")
            } footer: {
                if cannotBeMade {
                    Text(ui: "The file can't be made: something in your setup is too large for it, or damaged.")
                        .foregroundStyle(Theme.delete)
                } else if failed {
                    Text(ui: "The file couldn't be made. Try again.").foregroundStyle(Theme.delete)
                }
            }
        }
    }

    /// What a file sealed with the owner's own passphrase says instead of the words.
    private var chosenNotice: some View {
        Section {
            Label {
                Text(ui: "The file is sealed with the passphrase you chose.")
            } icon: {
                Image(systemName: Icons.locked)
            }
            .accessibilityIdentifier("setup.chosen")
        } header: {
            Text(ui: "Passphrase")
        } footer: {
            if purpose == .backup {
                Text(ui: "Remember it. Without it the file can't be opened.")
            } else {
                Text(ui: "Type it on your other device when you open the file there.")
            }
        }
    }

    /// The six words in pairs, large; the copy button only for a backup.
    private func passphrase(_ passphrase: SetupPassphrase, canCopy: Bool) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                if scenePhase == .active {
                    ForEach(Array(Self.pairs(passphrase).enumerated()), id: \.offset) { _, pair in
                        Text(verbatim: pair)
                    }
                } else {
                    ForEach(0..<3, id: \.self) { _ in Text(verbatim: "••••• •••••") }
                }
            }
            .font(.title2.weight(.semibold).monospaced())
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("setup.passphrase")
            if canCopy {
                Button {
                    copy(passphrase)
                } label: {
                    if copied {
                        ModuleLabel("Copied", systemImage: Icons.confirm)
                    } else {
                        ModuleLabel("Copy", systemImage: Icons.copy)
                    }
                }
                .accessibilityIdentifier("setup.copy")
            }
        } header: {
            Text(ui: "Passphrase")
        } footer: {
            if purpose == .backup {
                Text(
                    ui: """
                        Write it down and keep it apart from the file. It is shown only now, and without it \
                        the file can't be opened.
                        """)
            } else {
                Text(ui: "Type it on your other device when you open the file there. It is shown only now.")
            }
        }
    }

    static func pairs(_ passphrase: SetupPassphrase) -> [String] {
        var pairs: [String] = []
        var first: String?
        for word in passphrase.words {
            if let held = first {
                pairs.append(held + " " + word)
                first = nil
            } else {
                first = word
            }
        }
        if let first { pairs.append(first) }
        return pairs
    }

    private func make() async {
        guard let model, !isWorking else { return }
        isWorking = true
        failed = false
        defer { isWorking = false }
        weak = false
        switch await model.export(purpose: purpose, passphrase: own.isEmpty ? nil : own) {
        case .file(let url, let passphrase):
            made = Made(url: url, passphrase: passphrase)
            own = ""
            again = ""
        case .weakPassphrase: weak = true
        case .cancelled: break
        case .failed: failed = true
        case .cannotBeMade: cannotBeMade = true
        }
    }

    /// On this device only, and gone from the clipboard after two minutes.
    private func copy(_ passphrase: SetupPassphrase) {
        let life = Self.clipboardLife
        let expiry = Date().addingTimeInterval(Double(life.components.seconds))
        SetupClipboard().copyExpiring(passphrase.display, until: expiry, localOnly: true)
        copied = true
        Task {
            // "Copied" lasts as long as the clipboard keeps the words.
            try? await Task.sleep(for: life)
            copied = false
        }
    }
}
