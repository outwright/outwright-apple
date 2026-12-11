// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import OutwrightClient
import SwiftUI

/// Calendar's part of the sidebar: each account's calendars and the subscribed ones, each a
/// checkbox in its colour; a calendar's right-click menu gives its colour or its settings.
struct MacCalendarSidebar: View {
    @Bindable var navigation: MacNavigation
    let app: AppModel
    @Bindable var calendar: CalendarModel
    @State private var isAddingSubscription = false
    /// The subscribed calendar whose settings are open.
    @State private var openedSubscription: String?

    var body: some View {
        calendars
            .sheet(
                isPresented: Binding(get: { openedSubscription != nil }, set: { if !$0 { openedSubscription = nil } }),
                onDismiss: { app.openPending() },
                content: {
                    NavigationStack {
                        if let id = openedSubscription,
                            let held = calendar.subscribedCalendars.first(where: { $0.id == id }) {
                            SubscriptionView(app: app, subscription: held) { calendar.reload() }
                        }
                    }
                    .sheetSize(.form)
                })
            .sheet(
                isPresented: $isAddingSubscription, onDismiss: { app.openPending() },
                content: {
                    SubscriptionAddView(model: SubscriptionAddModel(app: app)) { calendar.added($0) }.sheetSize(.form)
                })
            .closesForEvents(isOpen: isAddingSubscription || openedSubscription != nil) {
                isAddingSubscription = false
                openedSubscription = nil
            }
            .closesForQuit($isAddingSubscription)
            .closesForQuit($openedSubscription)
    }

    private var calendars: some View {
        List {
            ForEach(calendar.calendarGroups, id: \.account.id) { group in
                Section {
                    ForEach(group.calendars) { cal in calendarRow(cal) }
                } header: {
                    Text(verbatim: group.account.name.isEmpty ? group.account.address : group.account.name)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Section {
                ForEach(calendar.subscribedCalendars) { cal in
                    calendarRow(cal)
                        .contextMenu {
                            Button { openedSubscription = cal.id } label: { Text(ui: "Calendar settings") }
                        }
                }
                Button { isAddingSubscription = true } label: {
                    Label(L10n.string("Add subscribed calendar"), systemImage: Icons.add)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            } header: {
                Text(ui: "Subscribed calendars")
            }
        }
        .accessibilityIdentifier("mac.calendars")
    }

    /// A calendar's checkbox in its colour; its colour menu on a right-click.
    private func calendarRow(_ cal: CalendarRow) -> some View {
        Toggle(isOn: Binding(
            get: { navigation.calendarSelection.contains(cal.id) },
            set: { _ in navigation.toggle(calendar: cal.id) })
        ) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: cal.name).lineLimit(1).truncationMode(.middle)
                if let failure = calendar.subscriptionFailures[cal.id] {
                    failure.text.font(.caption).foregroundStyle(.secondary)
                }
                if let refused = calendar.refusedCounts[cal.id] {
                    Text(ui: "\(refused) events could not be read").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .toggleStyle(.checkbox)
        .tint(Color(calendar: cal.colorValue))
        .contextMenu {
            Menu {
                ForEach(Array(CalendarPalette.colors.enumerated()), id: \.offset) { index, shade in
                    Button { calendar.setColor(shade, of: cal.id) } label: {
                        Text(ui: DrawerCalendars.colorName(index))
                    }
                }
                Divider()
                Button { calendar.setColor(nil, of: cal.id) } label: { Text(ui: "Calendar's own colour") }
            } label: {
                Text(ui: "Colour")
            }
        }
    }
}

/// Contacts' part of the sidebar: every address book, or one.
struct MacBookSidebar: View {
    @Bindable var navigation: MacNavigation
    @Bindable var contacts: ContactsModel

    var body: some View { books }

    /// The tag of All address books in the list's selection (no book's id is empty).
    private static let allBooks = ""

    private var books: some View {
        List(selection: Binding<String?>(
            get: { navigation.bookSelection ?? Self.allBooks },
            set: { chosen in navigation.bookSelection = chosen == Self.allBooks ? nil : chosen })
        ) {
            Label(L10n.string("All address books"), systemImage: Icons.contacts).tag(Self.allBooks)
            ForEach(contacts.bookGroups, id: \.account.id) { group in
                Section {
                    ForEach(group.books) { book in
                        Label {
                            Text(verbatim: book.name).lineLimit(1).truncationMode(.middle)
                        } icon: {
                            Image(systemName: Icons.personCard)
                        }
                        .tag(book.id)
                    }
                } header: {
                    Text(verbatim: group.account.name.isEmpty ? group.account.address : group.account.name)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .accessibilityIdentifier("mac.books")
    }
}
#endif
