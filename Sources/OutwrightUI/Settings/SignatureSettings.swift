// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// An account's signature, on its page; kept on the engine when the page or window closes and when the
/// app quits. The one place a signature is written.
struct SignatureSettings: View {
    let app: AppModel
    @State private var draft: SignatureDraft

    init(app: AppModel, account: String, draft: SignatureDraft? = nil) {
        self.app = app
        _draft = State(initialValue: draft ?? SignatureDraft(app: app, account: account))
    }

    var body: some View {
        Section {
            TextEditor(text: $draft.text)
                .font(.body)
                .frame(minHeight: 160)
                .disabled(draft.read == nil)
                .accessibilityIdentifier("settings.signature")
        } header: {
            Text(ui: "Signature")
        } footer: {
            Text(ui: "Added under every message you write from this account.")
        }
        // Read again when the engine answers again, so a page opened while it did not is filled.
        .task(id: SignatureRead(account: draft.account, answers: app.engineAnswers)) { await draft.load() }
        .keepsOnLeaving { draft.save(draft.account) }
    }
}

/// The signature written on an account's page: the account's as the daemon has it, and what is typed.
@MainActor @Observable
final class SignatureDraft {
    @ObservationIgnored let app: AppModel
    /// The account shown; another chosen keeps what was typed for the last one, and shows nothing
    /// until its own is read.
    var account: String? {
        didSet {
            guard account != oldValue else { return }
            save(oldValue)
            text = ""
            read = nil
        }
    }
    var text = ""
    /// The signature the daemon held when it was read (or last kept); nil until it is.
    private(set) var read: String?

    init(app: AppModel, account: String? = nil) {
        self.app = app
        self.account = account
    }

    /// The chosen account's signature, read from the daemon unless it was read already.
    func load() async {
        guard read == nil, let account, let signature = await app.settings.signature(of: account),
            account == self.account, read == nil
        else { return }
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

/// What the signature page reads on: the account shown, and the engine's answering again.
private struct SignatureRead: Hashable {
    var account: String?
    var answers: Int
}
