// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// The extra addresses an account sends from: each with a page of its own, and adding one, from
/// the addresses the server offers or typed.
struct SenderAddressesView: View {
    let app: AppModel
    let account: EngineAccount
    @State private var model: SenderAddressesModel
    @State private var isAdding = false

    init(app: AppModel, account: EngineAccount) {
        self.app = app
        self.account = account
        _model = State(
            initialValue: SenderAddressesModel(account: account.id, client: app.client) { [weak app] in
                await app?.reloadEngineAccounts()
            })
    }

    var body: some View {
        Form {
            if model.readFailed {
                Section { Text(ui: "The list couldn't be read. Try again.").foregroundStyle(.red) }
            }
            Section {
                ForEach(model.addresses) { sender in
                    NavigationLink {
                        SenderAddressView(app: app, account: account, model: model, sender: sender)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(verbatim: sender.address)
                            if !sender.name.isEmpty {
                                Text(verbatim: sender.name).font(.footnote).foregroundStyle(Theme.secondaryText)
                            }
                        }
                    }
                }
                Button {
                    model.startAdding()
                    isAdding = true
                } label: {
                    Text(ui: "Add address")
                }
                .accessibilityIdentifier("addresses.add")
            } footer: {
                Text(ui: "Other addresses you can send from with this account. Your mail server must allow each one.")
            }
            // A change or removal not kept (an address's page has closed) is said here.
            if !isAdding, let failure = model.failure {
                Section {
                    Text(verbatim: AddSenderAddressView.text(failure)).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(Text(ui: "Addresses"))
        .inlineNavigationTitle()
        .task { await model.load() }
        .sheet(isPresented: $isAdding) {
            NavigationStack { AddSenderAddressView(model: model) }.sheetSize(.form)
        }
        .closesForQuit($isAdding)
    }
}

/// One extra address's page opened by itself (a banner about it): the address as the engine has it,
/// or the account's addresses when it has it no longer.
struct SenderAddressPage: View {
    let app: AppModel
    let account: EngineAccount
    let address: String
    @State private var model: SenderAddressesModel
    @State private var loaded = false

    init(app: AppModel, account: EngineAccount, address: String) {
        self.app = app
        self.account = account
        self.address = address
        _model = State(
            initialValue: SenderAddressesModel(account: account.id, client: app.client) { [weak app] in
                await app?.reloadEngineAccounts()
            })
    }

    var body: some View {
        Group {
            if let sender = model.addresses.first(where: { $0.id == address.lowercased() }) {
                SenderAddressView(app: app, account: account, model: model, sender: sender)
            } else if loaded {
                SenderAddressesView(app: app, account: account)
            } else {
                ProgressView()
            }
        }
        .task {
            await model.load()
            loaded = true
        }
    }
}

/// Adding an address: one the server offers in a tap, or one typed; the server is asked first.
struct AddSenderAddressView: View {
    let model: SenderAddressesModel
    @State private var address = ""
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if !model.suggested.isEmpty {
                Section {
                    ForEach(model.suggested) { sender in
                        Button {
                            add(sender.address, name: sender.name, fromServer: model.suggestedFromServer)
                        } label: {
                            Text(verbatim: sender.address)
                        }
                    }
                } header: {
                    Text(ui: "From your mail server")
                }
            }
            Section {
                TextField(text: $address) { Text(ui: "Email address") }
                    .emailEntry()
                TextField(text: $name) { Text(ui: "Your name (optional)") }
            } header: {
                Text(ui: "Another address")
            }
            if let failure = model.failure {
                Section {
                    Text(verbatim: Self.text(failure)).foregroundStyle(.red)
                }
            }
        }
        .disabled(model.isWorking)
        .navigationTitle(Text(ui: "Add address"))
        .inlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button { dismiss() } label: { Text(ui: "Cancel") }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    add(address.trimmingCharacters(in: .whitespaces), name: name, fromServer: false)
                } label: {
                    Text(ui: "Add")
                }
                .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || model.isWorking)
            }
        }
    }

    private func add(_ address: String, name: String, fromServer: Bool) {
        Task {
            if await model.add(address: address, name: name, fromServer: fromServer) { dismiss() }
        }
    }

    static func text(_ failure: SenderAddressFailure) -> String {
        switch failure {
        case .refused(let answer):
            L10n.string("Your mail server does not let this account send from that address.") +
                (answer.trimmingCharacters(in: .whitespaces).isEmpty ? "" : " (\(answer))")
        case .unchecked: L10n.string("Your mail server could not be asked. Try again.")
        case .invalid: L10n.string("This is not an address the account can send from, or the account has it already.")
        case .notSaved: L10n.string("The address could not be saved.")
        }
    }
}

/// One extra address: its name, its signature (the account's unless it has its own), its
/// protection as the build's modules show it, and removing it.
struct SenderAddressView: View {
    let app: AppModel
    let account: EngineAccount
    let model: SenderAddressesModel
    @State private var sender: EngineSenderAddress
    @State private var isConfirmingRemoval = false
    @Environment(\.dismiss) private var dismiss

    init(app: AppModel, account: EngineAccount, model: SenderAddressesModel, sender: EngineSenderAddress) {
        self.app = app
        self.account = account
        self.model = model
        _sender = State(initialValue: sender)
    }

    /// The account as the modules' sections take it, for this address: they address it by the
    /// account's id and the address ("<id>/<address>").
    private var addressed: EngineAccount { account.seen(as: sender.address, name: sender.name) }

    var body: some View {
        Form {
            Section {
                TextField(text: $sender.name) { Text(ui: "Your name") }
            } header: {
                Text(ui: "Name")
            } footer: {
                Text(ui: "Left empty, mail from this address goes out under the account's name.")
            }
            Section {
                Toggle(isOn: Binding(get: { !sender.ownSignature }, set: { sender.ownSignature = !$0 })) {
                    Text(ui: "Use the account's signature")
                }
                if sender.ownSignature {
                    TextEditor(text: $sender.signature).frame(minHeight: 90)
                }
            } header: {
                Text(ui: "Signature")
            }
            ForEach(Array(app.modules.accountSections.enumerated()), id: \.offset) { _, module in
                module.section(for: addressed)
            }
            Section {
                Button(role: .destructive) {
                    isConfirmingRemoval = true
                } label: {
                    Text(ui: "Remove address")
                }
            } footer: {
                if let failure = model.failure {
                    Text(verbatim: AddSenderAddressView.text(failure)).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(Text(verbatim: sender.address))
        .inlineNavigationTitle()
        .keepsOnLeaving {
            let changed = model.addresses.contains { $0.id == sender.id && $0 != sender }
            guard !isConfirmingRemoval, changed else { return }
            let kept = sender
            // Waited for at Quit, which saves the page whether it closes then (a sheet) or not (a window).
            app.keepUntilQuit(Task { _ = await model.update(kept) })
        }
        .closesForQuit($isConfirmingRemoval)
        .confirmationDialog(Text(ui: "Remove address"), isPresented: $isConfirmingRemoval) {
            Button(role: .destructive) {
                let address = sender.address
                Task {
                    // Not removed: the page stays and says why.
                    if await model.remove(address) { dismiss() }
                }
            } label: {
                Text(ui: "Remove address")
            }
        } message: {
            Text(ui: "The account stops sending from this address. Its keys and certificates stay.")
        }
    }
}
