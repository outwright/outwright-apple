// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import OutwrightClient
import SwiftUI

/// The contacts in the Mac window's content column: by letter, chosen as in any Mac list, the
/// chosen one's card in the detail pane; a double-click edits it.
struct MacContactsColumn: View {
    let app: AppModel
    @Bindable var model: ContactsModel

    var body: some View {
        VStack(spacing: 0) {
            AttentionBanners(app: app)
            if model.failed {
                ProblemBanner(text: L10n.string("Contacts couldn't be read. Try again."))
            }
            if model.sections.isEmpty, app.hasNoAccount {
                NoAccountView(app: app, icon: Icons.contacts, message: "Add an account to see your contacts.")
                    .frame(maxHeight: .infinity)
            } else if model.sections.isEmpty {
                empty.frame(maxHeight: .infinity)
            } else {
                list
            }
        }
        .background(Theme.background)
        .task { await model.observe() }
        // The engine back after it was gone: the list is read again.
        .onChange(of: app.engineStatus) { _, status in if status == .ready { model.reload() } }
    }

    private var list: some View {
        List(selection: $model.selected) {
            ForEach(model.sections, id: \.letter) { section in
                Section {
                    ForEach(section.contacts) { contact in
                        row(contact).tag(contact.id)
                    }
                } header: {
                    Text(verbatim: section.letter)
                }
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: String.self) { ids in
            if ids.count == 1, let id = ids.first {
                Button { edit(id) } label: { ModuleLabel("Edit", systemImage: Icons.edit) }
            }
        } primaryAction: { ids in
            if ids.count == 1, let id = ids.first { edit(id) }
        }
        // Edit › Copy (⌘C): the chosen contact's name and address as text.
        .onCopyCommand {
            let chosen = model.sections.flatMap(\.contacts).filter { $0.id == model.selected }
            return MacListCopy.items(MacListCopy.text(chosen))
        }
        .accessibilityIdentifier("mac.contactList")
    }

    private func edit(_ id: String) {
        app.contactEditor = ContactEditorRequest(editing: id)
    }

    private func row(_ contact: ContactRow) -> some View {
        HStack(spacing: 10) {
            ContactAvatar(app: app, contact: contact, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: contact.name.isEmpty ? L10n.string("(No name)") : contact.name)
                    .lineLimit(1)
                let detail = contact.details.organization.isEmpty
                    ? (contact.details.emails.first?.value ?? "") : contact.details.organization
                if !detail.isEmpty && detail != contact.name {
                    Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// No contact: a search that found none, or where the first one comes from.
    private var empty: some View {
        ContentUnavailableView {
            ModuleLabel("No contacts", systemImage: Icons.contacts)
        } description: {
            Text(ui: model.searchText.isEmpty ? "Contacts from your servers show up here." : "No contact matches.")
        } actions: {
            if model.searchText.isEmpty, model.addState == .noBook {
                Button { app.isAddingAccount = true } label: { Text(ui: "Add account") }
            }
        }
    }
}
#endif
