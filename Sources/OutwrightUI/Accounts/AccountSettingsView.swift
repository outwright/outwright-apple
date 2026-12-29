// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// One account, everything about it: what is wrong with it first, whether it is on this device, its name
/// and sign-in, notifications, signature, mail sync, calendar and contacts, blocked senders, the
/// modules' sections, its addresses, its servers on a page of their own, and removing it.
struct AccountSettingsView: View {
    let app: AppModel
    let account: EngineAccount
    /// An extra address whose page is to open over this one (a banner about it), taken once it has.
    @Binding var opening: String?
    /// The extra address whose page is open over this one.
    @State private var openedAddress: String?
    /// The page open for a problem that explains itself; it stays open while the problem changes or goes.
    @State private var explanation: AnyView?
    /// The names as the owner edits them; kept on the engine when the page goes.
    @State private var name: String
    @State private var senderName: String
    @State private var initials: String
    @State private var isConfirmingRemoval = false
    /// Reset account's question, its failure, what it would lose and whether it runs (see `+Reset`).
    @State var resetting = ResettingPage()
    @State private var failed = false
    @State private var isRemoved = false
    @State private var isRemoving = false
    @State private var isCheckingRemoval = false
    @State private var newPassword = ""
    @State private var isCheckingPassword = false
    @State private var passwordResult: PasswordResult?
    @State private var unsent = UnsentWork(changes: 0, messages: 0)
    /// What the modules say about the removal: lines the confirmation adds, or a refusal with a way out.
    @State private var removalNotes = RemovalNotesShown()
    /// Server settings, pushed over this screen, holds the sheet (an address blanked): this screen's
    /// own hold below would otherwise let it go.
    @State private var serversHold = false
    @State var isChangingPhoneCopy = false
    /// Save contacts to iPhone as the app keeps it, read when the settings show.
    @State var savesToPhoneShown = false
    @State var contactsResult: ContactsResult?
    /// Unsent contact changes that turning the contacts off would lose, while asking.
    @State var unsentContacts = 0
    @State var isConfirmingCardDAVOff = false
    /// The same for the calendar (see `+Calendar`).
    @State var unsentEvents = 0
    @State var isConfirmingCalDAVOff = false
    @State var calendarsNotSaved = false
    /// Password was chosen as the sign-in: its sheet asks for it.
    @State var isChoosingPassword = false
    /// A sign-in or password problem brought the owner here: the password field is ready for it.
    @FocusState private var passwordFocused: Bool

    /// This account is being removed: by this page, or by one left while it ran (the Mac's Settings).
    private var isRemovingThis: Bool { isRemoving || app.settings.removal?.account == account.id }
    @Environment(\.dismiss) var dismiss

    init(app: AppModel, account: EngineAccount, opening: Binding<String?> = .constant(nil)) {
        self.app = app
        self.account = account
        _opening = opening
        _name = State(initialValue: account.name)
        _senderName = State(initialValue: account.senderName)
        _initials = State(initialValue: account.initials)
    }

    /// The account's settings as the engine last gave them: the contact and calendar settings
    /// change behind this screen.
    var stored: EngineAccountDetails? {
        app.accountDetails[account.id]
    }

    var body: some View {
        Form {
            if app.setup.isUnavailable(account) {
                unavailableSection
            }
            problemsSection
            OnThisDeviceSection(app: app, account: account)
            namesSection
            if Self.offersSignInChoice(stored) {
                signInChoiceSection
            }
            if stored?.signsInWithBrowser == true {
                providerSignInSection
            }
            if stored?.signsInWithBrowser == false {
                passwordSection
            }
            AccountNotificationsSections(app: app, account: account)
            SignatureSettings(app: app, account: account.id)
            MailSyncSections(app: app, account: account.id)
            contactsSection
            if stored?.calendars.via == "calDAV" {
                calendarSection
            }
            Section {
                BlockedSendersLink(app: app, account: account.id)
            }
            ForEach(Array(app.modules.accountSections.enumerated()), id: \.offset) { _, module in
                module.section(for: account)
            }
            AutoRepliesSection(app: app, account: account)
            Section {
                PageLink {
                    SenderAddressesView(app: app, account: account)
                } label: {
                    LabeledContent {
                        if !account.senders.isEmpty { Text(verbatim: "\(account.senders.count)") }
                    } label: {
                        Text(ui: "Addresses")
                    }
                }
                .accessibilityIdentifier("account.addresses")
            } footer: {
                Text(ui: "Other addresses you can send from with this account.")
            }
            Section {
                PageLink {
                    ServerSettingsView(app: app, account: account, holdsSheet: $serversHold)
                } label: {
                    Text(ui: "Server settings")
                }
                .accessibilityIdentifier("account.servers")
            }
            Section {
                resetButton
                Button(role: .destructive) {
                    isCheckingRemoval = true
                    Task {
                        defer { isCheckingRemoval = false }
                        // What would be lost can't be read: nothing is removed unwarned.
                        guard let work = await app.settings.unsentWork(of: account.id) else {
                            failed = true
                            return
                        }
                        unsent = work
                        removalNotes = RemovalNotesShown(await app.settings.removalNotes(of: account))
                        isConfirmingRemoval = removalNotes.refusal == nil
                    }
                } label: {
                    CheckingLabel(title: Text(ui: "Remove account"), checking: isCheckingRemoval)
                }
                .disabled(isCheckingRemoval || isRemoving || app.settings.removal != nil || app.settings.reset != nil)
            }
        }
        .navigationTitle(Text(account.address))
        .inlineNavigationTitle()
        .explanation($explanation)
        // While the account's mail is deleted, which takes a while on a large mailbox: the owner
        // sees it working, and nothing else is changed meanwhile.
        .overlay { progressCover(removing: isRemovingThis) }
        .navigationBarBackButtonHidden(isRemovingThis || isResettingThis)
        .interactiveDismissDisabled(isRemovingThis || isResettingThis || serversHold)
        .task { await app.reloadAccountDetails(only: account.id) }
        .onChange(of: opening, initial: true) { _, asked in
            guard let asked else { return }
            opening = nil
            openedAddress = asked
        }
        .pageDestination(item: $openedAddress) { address in
            SenderAddressPage(app: app, account: account, address: address)
        }
        .task {
            guard app.accountDetails[account.id]?.signsInWithBrowser != true, app.asksForPassword(account.id) else {
                return
            }
            // Once the page has come in: a field focused while it is pushed loses its keyboard.
            try? await Task.sleep(for: .milliseconds(600))
            passwordFocused = true
        }
        .keepsOnLeaving {
            // A removed account is not saved again; only what the owner changed goes to the engine.
            guard !isRemoved else { return }
            let id = account.id
            let names = AccountNames.edited(account, name: name, senderName: senderName, initials: initials)
            guard !names.isEmpty else { return }
            // Waited for at Quit, which saves the screen whether it closes then (a sheet) or not (a
            // window); a failure is told where the owner now is.
            app.settings.keepNames(id, names)
        }
        .closesForQuit($isConfirmingRemoval)
        .confirmationDialog(
            unsent.isEmpty
                ? Text(ui: "Remove this account from Outwright? Its mail stays on the server.")
                : Text(
                    ui: """
                        Unsent messages: \(unsent.messages). Changes the server hasn't got yet: \(unsent.changes). \
                        Removing the account now loses them.
                        """),
            isPresented: $isConfirmingRemoval, titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                guard !isRemoving, app.settings.removal == nil else { return }
                isRemoving = true
                Task {
                    do {
                        try await app.settings.removeAccount(account.id)
                        // Left on, so the page goes as it was, covered, never shown again on the way.
                        isRemoved = true
                        dismiss()
                    } catch {
                        isRemoving = false
                        failed = true
                    }
                }
            } label: {
                Text(ui: "Remove account")
            }
        } message: {
            if !removalNotes.lines.isEmpty { Text(verbatim: removalNotes.lines.joined(separator: "\n\n")) }
        }
        .removalRefusal($removalNotes.refusal)
        .closesForQuit($failed)
        .alert(Text(ui: "The account could not be removed."), isPresented: $failed) {
            Button { failed = false } label: { Text(ui: "OK") }
        }
        .closesForQuit($passwordResult)
        .alert(item: $passwordResult) { result in
            switch result {
            case .changed: Alert(title: Text(ui: "The password was changed."))
            case .refused: Alert(title: Text(ui: "The servers didn't accept the password. Nothing was changed."))
            case .unreachable: Alert(title: Text(ui: "Can't reach the server"))
            case .failed: Alert(title: Text(ui: "Your change was not saved"))
            }
        }
    }
}

extension AccountSettingsView {
    private var passwordSection: some View {
        Section {
            SecureField(text: $newPassword) { Text(ui: "New password") }
                .textContentType(.password)
                .focused($passwordFocused)
            Button {
                changePassword()
            } label: {
                Text(ui: "Change password")
            }
            .disabled(newPassword.isEmpty || isCheckingPassword)
        } header: {
            if let help = appPasswordHelp {
                Text(help.fieldTitle)
            } else {
                Text(ui: "Password")
            }
        } footer: {
            if let help = appPasswordHelp {
                VStack(alignment: .leading, spacing: 6) {
                    Text(help.note)
                    Link(help.linkTitle, destination: help.page)
                    if let steps = help.help { AppPasswordHelpButton(help: steps) }
                }
            } else {
                Text(
                    ui: """
                        The new password is checked with both servers and kept in the keychain only when \
                        both accept it.
                        """)
            }
        }
    }

    /// The account's provider signs in with an app password: its words for the password.
    private var appPasswordHelp: AppPasswordSignIn? {
        guard case .appPassword(let help) = app.setup.provider(of: account)?.signIn else { return nil }
        return help
    }

    /// What the account is called and the letters on its badge, and the name its mail goes out
    /// under; the address under them.
    private var namesSection: some View {
        Section {
            LabeledField("Description") {
                TextField(text: $name) { Text(verbatim: account.defaultName) }
                    .accessibilityIdentifier("accountSettings.description")
            }
            LabeledField("Initials") {
                TextField(text: $initials) {
                    let named = name.trimmingCharacters(in: .whitespaces)
                    Text(verbatim: Avatar.initials(
                        name: named.isEmpty ? account.defaultName : named, email: account.address, numbers: true))
                }
                .initialsEntry()
                .onChange(of: initials) { _, typed in
                    let kept = AccountNames.typedInitials(typed)
                    if kept != typed { initials = kept }
                }
                .accessibilityIdentifier("accountSettings.initials")
            }
            LabeledField("Your name") {
                TextField(text: $senderName) { Text(verbatim: "") }
                    .accessibilityIdentifier("accountSettings.senderName")
            }
        } header: {
            Text(ui: "Name")
        } footer: {
            Text(account.address)
        }
    }
}

extension AccountSettingsView {
    /// What is wrong with the account, first: a message that wasn't sent opens Drafts, one about an
    /// extra address that address's page; the rest is put right on this page.
    @ViewBuilder private var problemsSection: some View {
        let items = app.attention(for: account.id)
        if !items.isEmpty {
            Section {
                ForEach(items, id: \.self) { item in
                    if item.action == .drafts {
                        Button { app.act(on: item) } label: { problemRow(item) }
                            .accessibilityHint(Text(ui: "Opens the account's Drafts"))
                    } else if item.action == .explain {
                        Button { explanation = app.explanation(of: item) } label: { problemRow(item) }
                            .accessibilityHint(Text(ui: "Explains what to do"))
                    } else if let address = item.address {
                        // About one of the account's extra addresses: put right on its page.
                        Button { openedAddress = address } label: { problemRow(item) }
                            .accessibilityHint(Text(ui: "Opens the address's settings"))
                    } else {
                        problemRow(item)
                    }
                }
            }
        }
    }

    private func problemRow(_ item: AttentionItem) -> some View {
        Label {
            Text(item.text).foregroundStyle(.primary)
        } icon: {
            Image(systemName: Icons.warningFilled).foregroundStyle(Theme.warning)
        }
        .accessibilityIdentifier("account.problem")
    }
}

extension AccountSettingsView {
    fileprivate func changePassword() {
        isCheckingPassword = true
        Task {
            do throws(AccountSettingsError) {
                try await app.settings.changePassword(newPassword, for: account.id)
                newPassword = ""
                passwordResult = .changed
                await app.refresh()
            } catch {
                passwordResult = PasswordResult(failure: error)
            }
            isCheckingPassword = false
        }
    }
}

extension AccountSettingsView {
    enum ContactsResult: Identifiable {
        case denied, phoneFailed, notSaved
        var id: Self { self }
    }

    enum PasswordResult: Identifiable {
        case changed, refused, unreachable, failed
        var id: Self { self }

        /// What the owner is told when a password was not kept: the servers refused it, a server
        /// could not be reached, or the change failed otherwise.
        init(failure error: AccountSettingsError) {
            switch error {
            case .refused: self = .refused
            case .unreachable: self = .unreachable
            default: self = .failed
            }
        }
    }
}

extension View {
    /// The keyboard for typing a badge's initials: capitals, no corrections.
    fileprivate func initialsEntry() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.characters).autocorrectionDisabled()
        #else
        self.autocorrectionDisabled()
        #endif
    }
}
