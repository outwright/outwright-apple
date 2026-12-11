// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
public import Observation
import OutwrightClient
public import SwiftUI

/// An item of the Mac window's toolbar.
public enum MacToolbarItem: Hashable, Sendable {
    case newMessage, reply, replyAll, forward, delete, archive, move, flag, markRead, sync
    case today, previous, next, calendarView, newEvent
    case newContact
}

/// Which toolbar items the section in view shows, and which the selection enables: the mail items
/// exactly as the menu bar's Message menu (`MailActions`), New Message and Sync always.
public struct MacToolbarItems: Equatable, Sendable {
    public let section: Tab
    public let actions: MailActions?

    public init(section: Tab, actions: MailActions?) {
        self.section = section
        self.actions = actions
    }

    public var items: [MacToolbarItem] {
        switch section {
        case .mail: [.newMessage, .sync, .reply, .replyAll, .forward, .archive, .delete, .move, .flag, .markRead]
        case .calendar: [.today, .previous, .next, .calendarView, .newEvent]
        case .contacts: [.newContact]
        }
    }

    public func isEnabled(_ item: MacToolbarItem) -> Bool {
        guard items.contains(item) else { return false }
        // Mark as Read, or as Unread when every message is read: one item.
        if item == .markRead { return actions.map { $0.canMarkRead || $0.canMarkUnread } ?? false }
        guard let command = Self.command(item) else { return true }
        guard let actions else { return false }
        return MailCommandTarget(actions: actions) { _ in }.allows(command)
    }

    /// The mail command an item gives; nil for those that need no selection.
    static func command(_ item: MacToolbarItem) -> MailCommand? {
        switch item {
        case .reply: .reply
        case .replyAll: .replyAll
        case .forward: .forward
        case .delete: .delete
        case .archive: .archive
        case .move: .move
        case .flag: .flag
        case .markRead: nil
        case .newMessage, .sync, .today, .previous, .next, .calendarView, .newEvent, .newContact: nil
        }
    }
}

/// The Mac window's toolbar for the section in view: its items call what the menu bar calls (the
/// mail commands of the list's selection, the calendar's and the contacts' own).
struct MacToolbar: ToolbarContent {
    let app: AppModel
    let section: Tab
    let mail: MailCommandTarget?
    let inbox: InboxModel
    @Bindable var calendar: CalendarModel
    let contacts: ContactsModel
    /// The window is wide: New Message and the commands on the chosen mail carry their names.
    var labelled = false
    /// The Today pane beside the mail.
    @Binding var showsToday: Bool

    private var items: MacToolbarItems { MacToolbarItems(section: section, actions: mail?.actions) }

    var body: some ToolbarContent {
        switch section {
        case .mail: mailItems
        case .calendar: calendarItems
        case .contacts: contactItems
        }
    }

    // MARK: Mail

    @ToolbarContentBuilder private var mailItems: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            named(button("New Message", Icons.compose, .newMessage) { app.compose(.new) })
            button("Sync", Icons.newEngine, .sync) { Task { await app.syncNow() } }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            mailButton("Reply", Icons.reply, .reply, .reply)
            mailButton("Reply all", Icons.replyAll, .replyAll, .replyAll)
            mailButton("Forward", Icons.forward, .forward, .forward)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            named(mailButton("Archive", Icons.archive, .archive, .archive))
            named(mailButton("Delete", Icons.delete, .delete, .delete))
            named(mailButton("Move", Icons.move, .move, .move))
        }
        ToolbarItemGroup(placement: .primaryAction) {
            let flagged = mail?.actions.isFlagged == true
            named(mailButton(flagged ? "Unflag" : "Flag", flagged ? Icons.unflag : Icons.flagOutline, .flag, .flag))
            let reads = mail?.actions.canMarkRead != false
            named(mailButton(
                reads ? "Mark as read" : "Mark as unread", reads ? Icons.markRead : Icons.unread, .markRead,
                reads ? .markRead : .markUnread))
        }
        ToolbarItem(placement: .primaryAction) {
            Toggle(isOn: $showsToday) {
                Label { Text(ui: "Today") } icon: { Image(systemName: Icons.todayPane) }
            }
            .toggleStyle(.button)
            .help(Text(ui: showsToday ? "Hide Today" : "Show Today"))
            .accessibilityIdentifier("mac.todayToggle")
        }
    }

    /// An item with its name beside its picture while the window is wide, its picture alone else.
    @ViewBuilder private func named(_ item: some View) -> some View {
        if labelled { item.labelStyle(.titleAndIcon) } else { item }
    }

    private func mailButton(
        _ title: LocalizedStringKey, _ icon: String, _ item: MacToolbarItem, _ command: MailCommand
    ) -> some View {
        button(title, icon, item) { mail?(command) }
    }

    // MARK: Calendar

    @ToolbarContentBuilder private var calendarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            // Today in words, as every Mac calendar has it.
            Button { calendar.goToToday() } label: { Text(ui: "Today") }
                .help(Text(ui: "Today"))
            button("Previous", Icons.previousMonth, .previous) { calendar.step(-1) }
            button("Next", Icons.nextMonth, .next) { calendar.step(1) }
        }
        ToolbarItem(placement: .principal) {
            Picker(selection: $calendar.mode) {
                ForEach(MacCalendarViews.modes, id: \.self) { mode in
                    Text(ui: MacCalendarViews.name(mode)).tag(mode)
                }
            } label: {
                Text(ui: "View")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("mac.calendarView")
        }
        ToolbarItem(placement: .primaryAction) {
            button("New event", Icons.newEvent, .newEvent) { app.showNewEvent(day: calendar.anchorDay) }
                .disabled(calendar.refusesNewEvents)
        }
    }

    // MARK: Contacts

    @ToolbarContentBuilder private var contactItems: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            button("New contact", Icons.personAdd, .newContact) { app.showNewContact() }
                .disabled(!contacts.canAdd)
        }
    }

    /// An item: its picture, its name as its tooltip and for VoiceOver, enabled as `items` says.
    private func button(
        _ title: LocalizedStringKey, _ icon: String, _ item: MacToolbarItem, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label { Text(ui: title) } icon: { Image(systemName: icon) }
        }
        .help(Text(ui: title))
        .disabled(!items.isEnabled(item))
    }
}

/// The calendar's views the Mac's toolbar offers, as Outlook for Mac does.
enum MacCalendarViews {
    static let modes: [CalendarMode] = [.day, .workWeek, .week, .month]

    /// The Mac's window has the room for the weeks and never lies on its side; a view the toolbar
    /// does not offer (one chosen on a phone's layout) gives way to the week.
    @MainActor static func prepare(_ model: CalendarModel) {
        model.isRegularWidth = true
        model.isLandscape = false
        if !modes.contains(model.mode) { model.mode = .week }
    }

    static func name(_ mode: CalendarMode) -> LocalizedStringKey {
        switch mode {
        case .day: "Day"
        case .workWeek: "Work week"
        case .week: "Week"
        case .month: "Month"
        case .agenda: "Agenda"
        case .threeDay: "3 Day"
        }
    }
}

/// The window's search field: it searches the section in view. Mail and Calendar search through
/// the app's search (mail, people, events and files; the calendar its events), the results in the
/// content column; Contacts narrows its list. An empty or blank field shows the folder, never an
/// empty result, unless a person chosen among the results stands in its place; another section
/// starts with the field empty. Search closed from elsewhere (a folder chosen, a message opened from
/// outside the list) empties the field, and the field follows what the results put in it.
@MainActor @Observable
public final class MacSearch {
    @ObservationIgnored let app: AppModel
    @ObservationIgnored let contacts: ContactsModel
    public private(set) var section: Tab

    public init(app: AppModel, contacts: ContactsModel) {
        self.app = app
        self.contacts = contacts
        section = app.selectedTab
        // The Mac's search stands in the columns, its results opening beside them.
        app.searchInColumns = true
        followSearch()
    }

    public var text = "" {
        didSet { if text != oldValue { apply() } }
    }

    /// The mail commands of the search result's conversation in front, while the results show.
    var resultCommands: MailCommandTarget?

    /// Something other than blanks is typed.
    private var hasQuery: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// A person chosen among the results: their mail is searched.
    private var hasPerson: Bool { app.search?.token != nil }

    /// The results show in place of the list: while search is open, in Mail and Calendar; while
    /// something is typed, in Contacts.
    public var showsResults: Bool {
        switch section {
        case .mail, .calendar: app.isSearching && (hasQuery || hasPerson)
        case .contacts: hasQuery
        }
    }

    public func sectionChanged(to section: Tab) {
        guard section != self.section else { return }
        text = ""
        self.section = section
        apply()
    }

    /// The kinds of results can be chosen above them: in Mail; the calendar searches its events only,
    /// whose results it can show beside them.
    public var offersKinds: Bool { section != .calendar }

    /// Escape: the field empties and the folder shows again, a person's mail too.
    public func leave() {
        text = ""
        if section != .contacts, app.isSearching { app.isSearching = false }
    }

    /// The search asks the servers too (Return in the field).
    public func submit() {
        guard showsResults, let search = app.search else { return }
        Task { await search.submit() }
    }

    /// Watches the app's search, as long as this search lives, for it closing elsewhere.
    private func followSearch() {
        withObservationTracking {
            _ = app.isSearching
            _ = app.search?.query
            _ = app.search?.token
        } onChange: { [weak self] in
            // Told before the change: what it changed to is read once it is made.
            Task { @MainActor [weak self] in
                self?.searchChanged()
                self?.followSearch()
            }
        }
    }

    /// Search changed outside the field. Closed elsewhere (a folder chosen, a message or an account
    /// shown): the field empties. Its words changed by the results (a person chosen takes their
    /// place): the field shows what is searched now. The person taken away with nothing typed: the
    /// folder again.
    private func searchChanged() {
        guard section != .contacts else { return }
        guard app.isSearching, let search = app.search else {
            if hasQuery { text = "" }
            return
        }
        if search.query != text { text = search.query }
        if !hasQuery, !hasPerson { app.isSearching = false }
    }

    private func apply() {
        switch section {
        case .mail, .calendar:
            contacts.searchText = ""
            guard hasQuery || hasPerson else {
                if app.isSearching { app.isSearching = false }
                return
            }
            if !app.isSearching {
                app.searchText = text
                app.isSearching = true
            }
            app.search?.query = text
            if section == .calendar { app.search?.chip = .events }
        case .contacts:
            if app.isSearching { app.isSearching = false }
            contacts.searchText = text
        }
    }
}
#endif

#if os(macOS)
/// Find in the menu bar: what puts the focus in the window's search field. One window's is always
/// the same, whatever closure a redraw makes, so a redraw does not count as a change of the menu's
/// focused values (which would redraw the window again, without end).
public struct MacFind: Equatable {
    let focus: @MainActor () -> Void

    @MainActor public func callAsFunction() { focus() }

    public static func == (lhs: MacFind, rhs: MacFind) -> Bool { true }
}

extension FocusedValues {
    /// The search field of the Mac window in front.
    @Entry public var macFind: MacFind?
}
#endif
