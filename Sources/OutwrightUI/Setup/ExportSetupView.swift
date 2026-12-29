// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Back up, or move to another device as a file: what goes in, the owner's own passphrase, the
/// unlock, then the share sheet. The file is removed when the screen goes.
struct ExportSetupView: View {
    let app: AppModel
    let purpose: SetupPurpose
    @State private var model: SetupModel?
    @State private var made: URL?
    @State private var isWorking = false
    @State private var failed = false
    /// The owner's own passphrase, and it typed again.
    @State private var own = ""
    @State private var again = ""
    @State private var weak = false
    /// How far the passphrase typed has got toward what the file needs, as the engine says it; nil
    /// while nothing is typed or the engine can't say.
    @State private var strength: PassphraseStrength?
    /// The passphrase `strength` was told for: the file can be made only when that is what is typed.
    @State private var strengthOf = ""
    /// Choosing where the file is saved, and where it was.
    @State private var saving = false
    @State private var savedAt: URL?
    @State private var saveFailed = false
    /// Something in the setup can never go in a file: trying again would end the same.
    @State private var cannotBeMade = false
    /// The longest passphrase typed, in characters (the engine takes 1 KiB).
    static let longestPassphrase = 256

    var body: some View {
        Form {
            if let made, let model {
                chosenNotice
                Section {
                    if let savedAt {
                        // Where the file is now, said in words, so it can be found again.
                        Label {
                            let folder = Self.folderName(of: savedAt)
                            Text(ui: "Saved in \(folder) as \(savedAt.lastPathComponent)")
                        } icon: {
                            Image(systemName: Icons.succeeded)
                        }
                        .accessibilityIdentifier("setup.saved")
                        #if os(macOS)
                        Button { NSWorkspace.shared.activateFileViewerSelecting([savedAt]) } label: {
                            Text(ui: "Show in Finder")
                        }
                        #endif
                    } else {
                        Button { saving = true } label: { ModuleLabel("Save the file…", systemImage: Icons.backUp) }
                            .accessibilityIdentifier("setup.save")
                        ShareLink(item: made) { ModuleLabel("Send the file", systemImage: Icons.share) }
                            .accessibilityIdentifier("setup.share")
                    }
                } footer: {
                    if saveFailed {
                        Text(ui: "The file couldn't be saved there. Try another place.").foregroundStyle(Theme.delete)
                    } else if savedAt == nil {
                        if purpose == .backup {
                            Text(ui: "Save it somewhere you will find it, or send it to yourself.")
                        } else {
                            Text(ui: "AirDrop it to your other device, or save it where that device can open it.")
                        }
                    }
                }
                .fileMover(isPresented: $saving, file: made) { result in
                    switch result {
                    case .success(let url):
                        savedAt = url
                        saveFailed = false
                    case .failure:
                        saveFailed = true
                    }
                } onCancellation: {
                    // Closed without a place: the file stays, to be saved or sent.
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
                Text(ui: "You unlock first. The file opens only with the passphrase you choose below.")
            }
            Section {
                // The field is the row, its label the placeholder: on the Mac a labelled field is an
                // empty space beside the label, with nothing showing where to type.
                SecureField(text: $own, prompt: Text(ui: "Your own passphrase")) { Text(ui: "Your own passphrase") }
                    .labelsHidden()
                    .textContentType(.newPassword)
                    .accessibilityIdentifier("setup.own")
                if !own.isEmpty {
                    SecureField(text: $again, prompt: Text(ui: "Type it again")) { Text(ui: "Type it again") }
                        .labelsHidden()
                        .textContentType(.newPassword)
                        .accessibilityIdentifier("setup.ownAgain")
                }
                if let strength, !own.isEmpty { strengthRow(strength) }
                ShortHelp.passphrase()
            } header: {
                Text(ui: "Passphrase")
            } footer: {
                if weak {
                    Text(ui: "That is too easy to guess. Write a longer, more unusual sentence.")
                        .foregroundStyle(Theme.delete)
                } else if !own.isEmpty && again != own && !again.isEmpty {
                    Text(ui: "The two don't match.").foregroundStyle(Theme.delete)
                } else {
                    Text(
                        ui: """
                            Write a sentence of seven words or more that only you would think of. Unusual words \
                            count for more than ordinary ones; the bar fills as you type, and the file can be made \
                            once it is full. Without the sentence the file can't be opened.
                            """)
                }
            }
            .onChange(of: own) {
                weak = false
                own = String(own.prefix(Self.longestPassphrase))
            }
            // Asked again at each change, the earlier ask cancelled: what shows is for what is typed.
            .task(id: own) {
                let typed = own
                let told = typed.isEmpty ? nil : await model?.strength(of: typed)
                // An ask overtaken by a newer one leaves the bar as it was, never blank in between.
                guard !Task.isCancelled else { return }
                strength = told
                strengthOf = typed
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
                .disabled(
                    isWorking || model == nil || cannotBeMade || own.isEmpty || again != own
                        || strength?.enough != true || strengthOf != own)
                .accessibilityIdentifier("setup.make")
            } footer: {
                if cannotBeMade {
                    Text(ui: "The file can't be made: something in your setup is too large for it, or damaged.")
                        .foregroundStyle(Theme.delete)
                } else if failed {
                    Text(ui: "The file couldn't be made. Try again.").foregroundStyle(Theme.delete)
                } else if !own.isEmpty, strength?.enough == true, again.isEmpty {
                    // What stands between the owner and the file, said under the button that is greyed out.
                    Text(ui: "Type the passphrase again to make the file.").foregroundStyle(Theme.warning)
                }
            }
            if let model { SetupItemSections(items: model.items) }
        }
    }

    /// The folder a file was saved in as the system names it to the owner (iCloud Drive, not its
    /// container's name); its own name where the system has none.
    static func folderName(of file: URL) -> String {
        let folder = file.deletingLastPathComponent()
        return (try? folder.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? folder.lastPathComponent
    }

    /// How far the passphrase has got: a bar that fills as it is typed, and whether it is enough.
    private func strengthRow(_ strength: PassphraseStrength) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: Double(strength.share), total: 100)
                .tint(strength.enough ? Theme.success : Theme.warning)
            if strength.enough {
                Text(ui: "Strong enough").font(.footnote).foregroundStyle(Theme.success)
            } else {
                Text(ui: "Not strong enough yet").font(.footnote).foregroundStyle(Theme.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("setup.strength")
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

    private func make() async {
        guard let model, !isWorking else { return }
        isWorking = true
        failed = false
        defer { isWorking = false }
        weak = false
        switch await model.export(purpose: purpose, passphrase: own) {
        case .file(let url):
            made = url
            own = ""
            again = ""
        case .weakPassphrase: weak = true
        case .cancelled: break
        case .failed: failed = true
        case .cannotBeMade: cannotBeMade = true
        }
    }
}
