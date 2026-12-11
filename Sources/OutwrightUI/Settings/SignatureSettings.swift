// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Settings › Signature: each account's, chosen from a menu when there are several; kept on the engine
/// when another account is chosen, when the page or window closes and when the app quits. The one
/// place a signature is written.
struct SignatureSettings: View {
    let app: AppModel
    @AppStorage(SettingsKeys.defaultAccount) private var defaultAccount = ""
    @State private var draft: SignatureDraft

    init(app: AppModel, draft: SignatureDraft? = nil) {
        self.app = app
        _draft = State(initialValue: draft ?? SignatureDraft(app: app))
    }

    var body: some View {
        Form {
            if app.engineAccounts.isEmpty {
                Text(ui: "Add an account to give it a signature.").foregroundStyle(.secondary)
            } else {
                Section {
                    if app.engineAccounts.count > 1 {
                        Picker(selection: $draft.account) {
                            ForEach(app.engineAccounts) { Text(verbatim: $0.address).tag(Optional($0.id)) }
                        } label: {
                            Text(ui: "Account")
                        }
                    }
                    TextEditor(text: $draft.text)
                        .font(.body)
                        .frame(minHeight: 160)
                        .disabled(draft.read == nil)
                } header: {
                    Text(ui: "Signature")
                } footer: {
                    Text(ui: "Added under every message you write from this account.")
                }
            }
        }
        .formStyle(.grouped)
        // A signature not kept as another account was chosen is said on this page.
        .safeAreaInset(edge: .top, spacing: 0) { NotSavedBanner(app: app) }
        .onChange(of: app.engineAccounts.map(\.id), initial: true) { _, _ in
            draft.choose(defaultAccount: defaultAccount)
        }
        .task(id: draft.account) { await draft.load() }
        .onChange(of: draft.account) { old, _ in draft.save(old) }
        .keepsOnLeaving { draft.save(draft.account) }
    }
}

/// The signature written in Settings: the chosen account's as the daemon has it, and what is typed.
@MainActor @Observable
final class SignatureDraft {
    @ObservationIgnored let app: AppModel
    var account: String?
    var text = ""
    /// The signature the daemon held when it was read (or last kept); nil until it is.
    private(set) var read: String?

    init(app: AppModel) {
        self.app = app
    }

    /// The account the page shows: the one chosen on it while it is there, else the default account
    /// (the first while none is chosen or the chosen one is gone).
    func choose(defaultAccount kept: String) {
        let ids = app.engineAccounts.map(\.id)
        if let account, ids.contains(account) { return }
        let shown = app.shownDefaultAccount(kept)
        account = shown.isEmpty ? nil : shown
    }

    /// The chosen account's signature, read from the daemon.
    func load() async {
        read = nil
        guard let account, let signature = await app.settings.signature(of: account), account == self.account else {
            return
        }
        text = signature
        read = signature
    }

    /// What is typed for `id`, kept on the daemon when it changed (waited for at Quit); one the
    /// daemon did not keep is told where the owner now is, and is saved again the next time.
    func save(_ id: String?) {
        guard let id, let read, text != read else { return }
        let typed = text
        let settings = app.settings
        settings.keepOnLeaving { [weak self] in
            do throws(AccountSettingsError) {
                try await settings.setSignature(typed, for: id)
                if let self, self.account == id, self.read != nil { self.read = typed }
                return true
            } catch {
                return false
            }
        }
    }
}
