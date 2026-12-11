// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// An account's servers: where its mail comes and goes, and the CardDAV and CalDAV addresses, which
/// can be changed. Blanking an address that unsent changes still need asks before it goes (Return
/// and Back ask; no swipe leaves without the answer).
struct ServerSettingsView: View {
    let app: AppModel
    let account: EngineAccount
    /// Told whether this screen holds the sheet, for the screen it was pushed from, whose own
    /// `interactiveDismissDisabled` would otherwise decide for the sheet.
    @Binding var holdsSheet: Bool
    @State private var model: ServerSettingsModel
    @Environment(\.dismiss) private var dismiss

    init(app: AppModel, account: EngineAccount, holdsSheet: Binding<Bool>) {
        self.app = app
        self.account = account
        _holdsSheet = holdsSheet
        _model = State(initialValue: ServerSettingsModel(app: app, account: account))
    }

    private var stored: EngineAccountDetails? { model.stored }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Text(verbatim: stored.map { "\($0.imap.host):\($0.imap.port)" } ?? "")
                } label: {
                    Text(ui: "Incoming mail (IMAP)")
                }
                LabeledContent {
                    Text(verbatim: stored.map { "\($0.smtp.host):\($0.smtp.port)" } ?? "")
                } label: {
                    Text(ui: "Outgoing mail (SMTP)")
                }
                if model.showsUseJMAP {
                    Toggle(isOn: Binding(
                        get: { model.useJMAP },
                        set: { value in model.chooseUseJMAP(value) }
                    )) {
                        Text(ui: "Use JMAP")
                    }
                        .accessibilityIdentifier("account.useJMAP")
                }
            } header: {
                Text(ui: "Mail")
            }
            if stored?.contacts.via == "cardDAV", stored?.contacts.isOff == false {
                Section {
                    TextField(text: $model.cardDAV) { Text(ui: "CardDAV address") }
                        .emailEntry()
                        .onSubmit { Task { await model.saveCardDAV() } }
                        .accessibilityIdentifier("account.cardDAV")
                } header: {
                    Text(ui: "Contacts")
                }
            }
            if stored?.calendars.via == "calDAV", stored?.calendars.isOff == false {
                Section {
                    TextField(text: $model.calDAV) { Text(ui: "CalDAV address") }
                        .emailEntry()
                        .onSubmit { Task { await model.saveCalDAV() } }
                        .accessibilityIdentifier("account.calDAV")
                } header: {
                    Text(ui: "Calendar")
                }
            }
        }
        .navigationTitle(Text(ui: "Server settings"))
        .inlineNavigationTitle()
        // The hidden back button also stops the edge swipe; the Settings sheet is held the same way.
        .navigationBarBackButtonHidden(model.isBlanking)
        .interactiveDismissDisabled(model.isBlanking)
        .holdsPageSheet(model.isBlanking)
        .onChange(of: model.isBlanking, initial: true) { _, blanking in holdsSheet = blanking }
        .onDisappear { holdsSheet = false }
        .toolbar {
            if model.isBlanking {
                ToolbarItem(placement: .navigation) {
                    Button { Task { if await model.leave() { dismiss() } } } label: {
                        Label { Text(ui: "Back") } icon: { Image(systemName: Icons.back) }
                    }
                        .accessibilityIdentifier("account.back")
                }
            }
        }
        .keepsOnLeaving {
            // Waited for at Quit, which saves the screen whether it closes then (a sheet) or not (a window).
            let model = model
            app.keepUntilQuit(Task { await model.keepOnLeaving() })
        }
        // The stored address changed (a lookup found one, the switch, a refresh): the field shows it,
        // unless the owner has typed something else, so a field left behind is never saved over it.
        .onChange(of: model.storedCardDAV) { old, new in model.storedChanged(.contacts, from: old, to: new) }
        .onChange(of: model.storedCalDAV) { old, new in model.storedChanged(.calendars, from: old, to: new) }
        .closesForQuit($model.isConfirmingCardDAVOff)
        .confirmationDialog(
            Text(ui: "\(model.unsentContacts) contact changes that haven't reached the server will be lost."),
            isPresented: $model.isConfirmingCardDAVOff, titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                Task { if await model.confirmOff(.contacts) { dismiss() } }
            } label: {
                Text(ui: "Turn off contacts")
            }
            Button(role: .cancel) {
                model.cancelOff(.contacts)
            } label: {
                Text(ui: "Cancel")
            }
        }
        .closesForQuit($model.isConfirmingCalDAVOff)
        .confirmationDialog(
            Text(ui: "\(model.unsentEvents) event changes that haven't reached the server will be lost."),
            isPresented: $model.isConfirmingCalDAVOff, titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                Task { if await model.confirmOff(.calendars) { dismiss() } }
            } label: {
                Text(ui: "Turn off the calendar")
            }
            Button(role: .cancel) {
                model.cancelOff(.calendars)
            } label: {
                Text(ui: "Cancel")
            }
        }
        .closesForQuit($model.notSaved)
        .alert(Text(uiNamingDevice: "The change couldn't be saved on this phone."), isPresented: $model.notSaved) {
            Button { model.notSaved = false } label: { Text(ui: "OK") }
        }
    }
}
