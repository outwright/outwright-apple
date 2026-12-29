// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import SwiftUI

/// The section in view beside the sidebar. The calendar's days take the window's width, an event's
/// details in a card beside them; mail and contacts are a list with what is chosen in it beside.
struct MacSectionDetail: View {
    let app: AppModel
    let navigation: MacNavigation
    let search: MacSearch
    let inbox: InboxModel
    let mail: MacMailSelection
    let commands: MacMailCommands
    let conversations: MacConversations
    let calendar: CalendarModel
    let contacts: ContactsModel
    let todayCalendar: CalendarModel
    /// The Today pane stands beside the mail.
    @AppStorage(SettingsKeys.macTodayPane) private var showsToday = true
    /// The width the message list was dragged to.
    @AppStorage(SettingsKeys.macListWidth) private var listWidth: Double = MacPaneBounds.list.standard
    /// The width an event's details were dragged to.
    @AppStorage(SettingsKeys.macEventPaneWidth) private var eventPaneWidth: Double = MacPaneBounds.event.standard

    /// The calendar was opened once: its days are kept from then on.
    @State private var calendarOpened = false

    var body: some View {
        // Each section's panes are kept once built, hidden under the one in view: a switch shows
        // them as they were, where tearing one down and building it again took seconds.
        let inCalendar = navigation.section == .calendar
        ZStack {
            listPanes.keptHidden(inCalendar)
            if calendarOpened || inCalendar {
                calendarDetail.keptHidden(!inCalendar)
            }
        }
        .onChange(of: navigation.section, initial: true) { _, now in
            if now == .calendar { calendarOpened = true }
            // A kept section shown again shows what it held: marked once the switch is drawn, the
            // main queue's next turn coming after the frame is committed (perf builds only).
            let mark: PerfMark? = switch now {
            case .calendar: .calendar
            case .contacts: .contacts
            case .mail: nil
            }
            if let mark {
                DispatchQueue.main.async { PerfMarks.shown(mark, content: UUID()) }
            }
        }
    }

    /// Mail's and the contacts' panes: the list, what is chosen in it, and the Today pane.
    private var listPanes: some View {
        // The list, the reading pane and the Today pane are cards side by side in the one
        // column, under the toolbar as Outlook's are; the list's edge is dragged as the
        // split view's divider was, a divider that would reach up through the toolbar.
        HStack(spacing: 0) {
            MacContentColumn(
                app: app, section: navigation.section, search: search, inbox: inbox, mail: mail,
                commands: commands, conversations: conversations, contacts: contacts)
                .macPane(width: $listWidth, bounds: .list, edge: .trailing)
            MacReadingPane(
                app: app, section: navigation.section, search: search, inbox: inbox, mail: mail, contacts: contacts)
                .frame(maxWidth: .infinity, maxHeight: .infinity).macPane()
            if todayShown {
                // Kept, with no width, while the contacts show: coming back to Mail does not build
                // its days again.
                let inContacts = navigation.section == .contacts
                MacTodayCard(
                    app: app, model: todayCalendar, shownCalendars: calendar.shownCalendars,
                    isShown: $showsToday)
                    .frame(width: inContacts ? 0 : nil)
                    .clipped()
                    .keptHidden(inContacts)
            }
        }
        .padding(MacPaneStyle.inset)
        .navigationSplitViewColumnWidth(
            min: MacPaneBounds.list.narrowest + 360,
            ideal: MacPaneBounds.list.standard + 640 + MacPaneBounds.today.standard)
    }

    /// The Today pane is shown: in Mail, while it is chosen, and not over search's results. It stays,
    /// hidden, while the calendar or the contacts are in view, so coming back to Mail does not build
    /// its days again.
    private var todayShown: Bool {
        showsToday && !search.showsResults
    }

    /// The calendar (its search results while the field holds a search), and the details of the event
    /// chosen in a card beside it, under the toolbar as the Today pane is.
    private var calendarDetail: some View {
        HStack(spacing: 0) {
            Group {
                if search.showsResults, let model = app.search {
                    SearchView(app: app, model: model, inMacColumn: true, offersKinds: search.offersKinds)
                } else {
                    MacCalendarColumn(app: app, model: calendar)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .macPane()
            if let event = navigation.eventInPane {
                EventDetailsView(app: app, request: event, closesPane: { app.eventToShow = nil })
                    .id(event.id)
                    .macPane(width: $eventPaneWidth, bounds: .event)
            }
        }
        .padding(MacPaneStyle.inset)
    }
}

/// The list beside the sidebar: Mail's (search's results while the field holds a search), or the
/// contacts.
struct MacContentColumn: View {
    let app: AppModel
    /// The section in view, given by the detail: the column never reads it itself, so a switch to the
    /// calendar takes the column away without drawing it once more.
    let section: Tab
    let search: MacSearch
    let inbox: InboxModel
    let mail: MacMailSelection
    let commands: MacMailCommands
    let conversations: MacConversations
    let contacts: ContactsModel

    /// The contacts were opened once: their column is kept from then on.
    @State private var contactsOpened = false

    var body: some View {
        // Only Mail's own list, never under search's results, the contacts or the calendar.
        let mailShown = section == .mail && !search.showsResults
        // The mail list is kept under the others, hidden: coming back to it shows the table as it
        // was, where building it again (every row measured and laid out) took seconds.
        ZStack {
            MacMailColumn(
                app: app, inbox: inbox, selection: mail, commands: commands, conversations: conversations,
                isShown: mailShown)
                .keptHidden(!mailShown)
            if section == .mail, search.showsResults, let model = app.search {
                SearchView(app: app, model: model, inMacColumn: true)
                    // Next and Previous Message go through the messages found.
                    .focusedSceneValue(
                        \.macListKeys, MacListKeys { [app] key in app.showNeighbourResult(key, of: model) })
            }
            if contactsOpened || section == .contacts {
                MacContactsColumn(app: app, model: contacts)
                    .keptHidden(section != .contacts)
            }
        }
        .onChange(of: section, initial: true) { _, now in
            if now == .contacts { contactsOpened = true }
        }
    }
}

/// What is chosen in the list, beside it: the conversation (a search result's while search shows),
/// the count of those chosen, or the contact.
struct MacReadingPane: View {
    let app: AppModel
    /// The section in view, given by the detail (as `MacContentColumn`'s).
    let section: Tab
    let search: MacSearch
    let inbox: InboxModel
    let mail: MacMailSelection
    let contacts: ContactsModel

    var body: some View {
        switch section {
        case .mail where search.showsResults:
            if let id = app.searchSelection {
                MessageView(
                    app: app, model: ThreadModel(app: app, message: id), isListHidden: .constant(false),
                    onGone: { if app.searchSelection == id { app.searchSelection = nil } }, follows: id,
                    inMacPane: true)
                    .id(id)
            } else {
                MacEmptyDetail(text: "No message selected", icon: Icons.search)
            }
        case .calendar:
            // The mail's panes are hidden under the calendar: no conversation kept open there, so
            // none prints, follows or marks new mail read out of sight.
            Color.clear
        case .mail:
            if let id = mail.conversation {
                MessageView(
                    app: app, model: ThreadModel(app: app, message: id, seed: inbox.row(id)),
                    isListHidden: .constant(false),
                    onGone: { if mail.conversation == id, !inbox.shows(id) { mail.rows = [] } }, follows: id,
                    shows: mail.choice, inMacPane: true, publishesCommands: false)
                    // The same pane while it is the same conversation: a reply joins it.
                    .id(conversationKey(id))
            } else if mail.rows.count > 1 {
                MacEmptyDetail(text: "\(mail.rows.count) conversations selected", icon: Icons.mail)
            } else {
                MacEmptyDetail(text: "No message selected", icon: Icons.mail)
            }
        case .contacts:
            if let id = contacts.selected {
                PersonCardView(
                    app: app, request: PersonRequest(contact: id, account: contacts.contact(id)?.account),
                    presentation: .pane)
                    .id(id)
            } else {
                MacEmptyDetail(text: "No contact selected", icon: Icons.contacts)
            }
        }
    }

    /// What keeps the reading pane the same view: the row's conversation, from the rows chosen (kept
    /// as they change), never a look through the list.
    private func conversationKey(_ id: String) -> AnyHashable {
        guard let row = mail.chosenRows.first(where: { $0.id == id }) else { return id }
        return [AnyHashable(row.account), AnyHashable(row.thread)]
    }
}
/// A view kept in place while another shows: not drawn, not touched, not read out.
extension View {
    func keptHidden(_ hidden: Bool) -> some View {
        // Disabled too: out of the key-view loop, its shortcuts and its commands, so a key pressed
        // in the section shown never reaches a hidden one.
        opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden).disabled(hidden)
    }
}
#endif
