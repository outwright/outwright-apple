// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Where Add account stands, which decides how it is left.
enum AddAccountPlacement {
    /// A sheet from the drawer's plus or an empty screen: Cancel closes it.
    case sheet
    /// The first account: nothing to go back to, so no Cancel.
    case firstRun
    /// A page of Settings: the back button leaves it.
    case pushed
}

/// Add account as a sheet or the first run's full screen, in a navigation stack of its own.
struct AddAccountSheet: View {
    let app: AppModel
    let placement: AddAccountPlacement

    var body: some View {
        NavigationStack {
            AddAccountView(app: app, placement: placement)
        }
        .interactiveDismissDisabled(placement == .firstRun && app.engineAccounts.isEmpty)
    }
}

/// Adding an account: the address first, which goes to the sign-in of a provider that claims it;
/// otherwise name, password and user name, with the servers found behind "Server settings" (open,
/// and the build's providers offered above them, when none was found, one asking for an app
/// password on a step of its own that Back leaves); Connect signs in to both
/// servers before anything is kept. The address stays editable, and editing it looks it up again.
/// It ends on `AccountAddedView`.
struct AddAccountView: View {
    let app: AppModel
    let placement: AddAccountPlacement
    @State private var model: AddAccountModel
    /// Continue is under way: asking the engine whose the address is, then its provider's sign-in
    /// or the own server's lookup. Cancelled when the screen goes.
    @State private var lookup: Task<Void, Never>?
    @State private var isLookingUp = false
    @State private var failure: AddAccountError?
    /// Connect was pressed with a server outside the address's domain: asked before the password goes.
    @State private var isAskingToAllow = false
    /// The build's providers, in the composition's order.
    private var providers: [any AccountProvider] { app.modules.providers }
    @State private var providerFailure: String?
    /// The account the flow ended with, and whether it was only signed in again.
    @State private var outcome: AddAccountOutcome?
    /// The pause on "Signed in again" before the screen closes.
    @State private var closing: Task<Void, Never>?
    @State private var showsServers = false
    @State private var showsHelp = false
    @Environment(\.dismiss) private var dismiss

    init(app: AppModel, placement: AddAccountPlacement) {
        self.app = app
        self.placement = placement
        _model = State(initialValue: AddAccountModel(app: app))
    }

    var body: some View {
        Group {
            if let outcome {
                AccountAddedView(outcome: outcome, addAnother: addAnother, done: { dismiss() })
            } else {
                withAlerts(form, onStep: false)
            }
        }
        .navigationTitle(Text(ui: "Add account"))
        .inlineNavigationTitle()
        .navigationBarBackButtonHidden(outcome != nil)
        .navigationDestination(isPresented: showsOfferedProvider) { withAlerts(offeredProviderStep, onStep: true) }
        .onDisappear {
            lookup?.cancel()
            closing?.cancel()
        }
    }

    private var form: some View {
        Form {
            if placement == .firstRun, !model.hasLookedUp { FirstRunBringSection(app: app) }
            Section {
                TextField(text: $model.email) { Text(ui: "Email address") }
                    .emailEntry()
                    .accessibilityIdentifier("addAccount.email")
                    .disabled(isLookingUp)
            } footer: {
                if model.hasLookedUp, model.discoveryFailed {
                    Text(ui: "Couldn't find the servers for this address. Enter them below.")
                } else if !model.hasLookedUp {
                    Text(ui: "Only the address's domain is looked up, to find its mail servers.")
                }
            }
            if model.hasLookedUp {
                if model.offersProviders, model.appPassword == nil || model.isOnOfferedProvider { providerButtons }
                details
            } else if placement == .firstRun {
                FirstRunRestoreSection(app: app)
            }
        }
        .toolbar {
            if placement == .firstRun {
                // No Cancel here, so Help is reached from this screen itself.
                ToolbarItem(placement: .cancellationAction) {
                    Button { showsHelp = true } label: { Image(systemName: Icons.help) }
                        .accessibilityLabel(Text(ui: "Help"))
                        .accessibilityIdentifier("addAccount.help")
                }
            }
            if placement == .sheet {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        lookup?.cancel()
                        dismiss()
                    } label: {
                        Text(ui: "Cancel")
                    }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                if isLookingUp || model.isDiscovering || model.isConnecting || isSigningIn {
                    ProgressView()
                } else if model.hasLookedUp {
                    connectButton
                } else {
                    Button { lookUp() } label: {
                        Text(ui: "Continue")
                    }
                    .disabled(!model.isAddressValid)
                }
            }
        }
        .closesForQuit($showsHelp)
        .sheet(isPresented: $showsHelp) {
            HelpView(mac: app.capabilities.windows).presentationDetents([.medium, .large]).sheetSize(.card)
        }
        .closesForQuit($isAskingToAllow)
        .closesForQuit($failure)
        .closesForQuit { providerFailure = nil }
    }

    /// The add's questions and failures, said on whichever is shown: the form, or the offered
    /// provider's step pushed over it (`onStep`), never on both at once.
    private func withAlerts(_ content: some View, onStep: Bool) -> some View {
        content
            .alert(
                Text(ui: "Allow \(hostsToAllow)?"), isPresented: shown($isAskingToAllow, onStep: onStep)
            ) {
                Button {
                    model.confirmServers()
                    connect()
                } label: {
                    Text(ui: "Allow")
                }
                Button(role: .cancel) {} label: { Text(ui: "Cancel") }
            } message: {
                Text(
                    ui: """
                        The servers for \(model.email) are at \(hostsToAllow), not at \(model.domain ?? ""). \
                        Your password is sent there. Allow only servers you know.
                        """)
            }
            .alert(
                Text(ui: "The account was not added"),
                isPresented: shown(Binding(presenting: $failure), onStep: onStep), presenting: failure
            ) { _ in
                Button { failure = nil } label: { Text(ui: "OK") }
            } message: { error in
                if error == .refused, let words = model.refusedText {
                    Text(words)
                } else {
                    Text(ui: Self.explanation(error))
                }
            }
            .alert(
                Text(ui: "The account was not added"),
                isPresented: shown(.constant(providerFailure != nil), onStep: onStep),
                presenting: providerFailure
            ) { _ in
                Button { providerFailure = nil } label: { Text(ui: "OK") }
            } message: { text in
                Text(text)
            }
    }

    /// `presented`, only while the place it is said on (the form or the step) is the one shown.
    private func shown(_ presented: Binding<Bool>, onStep: Bool) -> Binding<Bool> {
        Binding {
            presented.wrappedValue && model.isOnOfferedProvider == onStep
        } set: { presented.wrappedValue = $0 }
    }

    private var connectButton: some View {
        Button {
            connect()
        } label: {
            Text(ui: "Connect")
        }
        .disabled(model.typedPassword.isEmpty)
    }

    /// An offered provider that signs in with an app password is a step of its own, so the back
    /// button gives the own server's form again (#142). Once the account is added the step is
    /// popped, without going back, for the destination is held by the screen, not by the form
    /// that goes then: a step held by the form would stay over the added page.
    private var showsOfferedProvider: Binding<Bool> {
        Binding {
            model.isOnOfferedProvider && outcome == nil
        } set: { shown in
            if !shown, outcome == nil { model.leaveOfferedProvider() }
        }
    }

    /// The address and the chosen provider's app password, with Connect.
    @ViewBuilder private var offeredProviderStep: some View {
        Form {
            Section {
                LabeledContent {
                    Text(verbatim: model.email)
                } label: {
                    Text(ui: "Email address")
                }
            }
            if let help = model.appPassword {
                AppPasswordFields(model: model, password: $model.providerPassword, help: help)
            }
        }
        .navigationTitle(Text(ui: "Add account"))
        .inlineNavigationTitle()
        // Back mid-connect would show the own server's form while the provider's add goes on.
        .navigationBarBackButtonHidden(model.isConnecting)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if model.isConnecting {
                    ProgressView()
                } else {
                    connectButton
                }
            }
        }
    }

    /// The build's providers, offered when no servers were found for an address none claims.
    private var providerButtons: some View {
        ForEach(providers.indices, id: \.self) { index in
            let provider = providers[index]
            Section {
                Button { choose(provider) } label: { Text(provider.addTitle) }
                    .disabled(isSigningIn || isLookingUp)
                    .accessibilityIdentifier(provider.addIdentifier)
            } footer: {
                if let note = provider.addNote {
                    Text(note)
                }
            }
        }
    }

    /// The hosts outside the address's domain, as a list for a sentence.
    private var hostsToAllow: String {
        model.hostsToConfirm.formatted(.list(type: .and))
    }

    /// Connect: the engine adds the account; servers it found outside the domain are asked about
    /// first (the alert), and Allow connects again with the owner's yes.
    private func connect() {
        Task {
            let added: EngineAccount
            do throws(AddAccountError) {
                added = try await model.connect()
            } catch {
                if error == .serversNotConfirmed {
                    isAskingToAllow = true
                } else {
                    failure = error
                }
                return
            }
            finish(added, signedInAgain: false)
        }
    }

    private var isSigningIn: Bool {
        providers.contains { app.setup.isSigningIn(provider: $0.id) }
    }

    static func explanation(_ error: AddAccountError) -> LocalizedStringKey {
        switch error {
        case .incomplete: "Fill in the address, the password and both servers."
        case .alreadyAdded: LocalizedStringKey(DeviceKind.naming("This address is already on the phone."))
        case .serversNotConfirmed: "Confirm the servers before the password is sent to them."
        case .refused: "The server did not accept the user name and password."
        case .unreachable: "The incoming server could not be reached or signed in to."
        case .notAdded: LocalizedStringKey(DeviceKind.naming("The account could not be saved on this phone."))
        }
    }
}

/// The form under the address: an app password for a provider that signs in with one, else the
/// owner's own server's name, password, user name and servers.
extension AddAccountView {
    @ViewBuilder private var details: some View {
        if let help = model.appPassword, !model.isOnOfferedProvider {
            AppPasswordFields(model: model, password: $model.password, help: help)
        } else {
            OwnServerFields(model: model, showsServers: $showsServers)
        }
    }
}

/// Continue and the providers' buttons.
extension AddAccountView {
    /// Continue: the sign-in of the provider whose address it is, or else the owner's own
    /// server's lookup (the model's `proceed`).
    private func lookUp() {
        run { await signedIn { () throws(ProviderSignInError) in try await model.proceed() } }
    }

    /// An offered provider's button: its sign-in in the browser with the address typed, or the
    /// form turned to its app password.
    private func choose(_ provider: any AccountProvider) {
        guard provider.signIn == .browser else {
            model.choose(provider)
            return
        }
        add(with: provider)
    }

    /// An offered provider's sign-in in the browser, with the address typed.
    private func add(with provider: any AccountProvider) {
        run { await signedIn { () throws(ProviderSignInError) in try await model.signIn(with: provider) } }
    }

    /// One step of Continue at a time, kept so leaving the screen cancels it.
    private func run(_ step: @escaping @MainActor () async -> Void) {
        lookup?.cancel()
        lookup = Task {
            isLookingUp = true
            await step()
            // A step cancelled for the next one leaves the spinner to it.
            if !Task.isCancelled { isLookingUp = false }
        }
    }

    /// A sign-in's end: the flow finishes with the account it gave, a failure is said, and a
    /// cancelled one (or a lookup that showed the form) leaves the screen as it is.
    private func signedIn(_ step: () async throws(ProviderSignInError) -> EngineAccount?) async {
        // The phone's accounts as the sign-in starts: the engine lists a new account as soon as it
        // has it, which may be before this returns.
        let held = Set(app.engineAccounts.map(\.id))
        let added: EngineAccount
        do throws(ProviderSignInError) {
            guard let account = try await step() else { return }
            added = account
        } catch {
            if case let .failed(text) = error { providerFailure = text }
            return
        }
        guard !Task.isCancelled else { return }
        // An address already on the phone is only signed in again.
        finish(added, signedInAgain: held.contains(added.id))
    }

    /// The flow's end: the account is on the phone. A new one is told and its mail read; one signed
    /// in again is told for a moment and the screen closes (its notifications stay as they were).
    private func finish(_ account: EngineAccount, signedInAgain: Bool) {
        outcome = AddAccountOutcome(account: account, signedInAgain: signedInAgain)
        if signedInAgain {
            closing = Task {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                dismiss()
            }
            Task { await app.refresh() }
        } else {
            Task { await app.setup.accountAdded(account) }
        }
    }

    /// "Add another account": the form starts over.
    private func addAnother() {
        lookup?.cancel()
        model = AddAccountModel(app: app)
        showsServers = false
        outcome = nil
    }
}
