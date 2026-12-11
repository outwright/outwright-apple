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

    var body: some View {
        if navigation.section == .calendar {
            calendarDetail
        } else {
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
                    MacTodayCard(
                        app: app, model: todayCalendar, shownCalendars: calendar.shownCalendars,
                        isShown: $showsToday)
                }
            }
            .padding(MacPaneStyle.inset)
            .navigationSplitViewColumnWidth(
                min: MacPaneBounds.list.narrowest + 360,
                ideal: MacPaneBounds.list.standard + 640 + MacPaneBounds.today.standard)
        }
    }

    /// The Today pane is shown: in Mail, while it is chosen, and not over search's results.
    private var todayShown: Bool {
        showsToday && navigation.section == .mail && !search.showsResults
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

    var body: some View {
        switch section {
        case .mail where search.showsResults:
            if let model = app.search {
                SearchView(app: app, model: model, inMacColumn: true)
            }
        case .mail, .calendar:
            MacMailColumn(app: app, inbox: inbox, selection: mail, commands: commands, conversations: conversations)
        case .contacts:
            MacContactsColumn(app: app, model: contacts)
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
        case .mail, .calendar:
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
#endif
