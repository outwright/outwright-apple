// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// The event editor sheet: ✕, the calendar with its account, ✓; then the title with the calendar's
/// colour, People, All day, the start and end with the length, the time zone, the place, the
/// reminder, the repeat (its custom screen pushed), Show as, Private and the notes.
struct EventEditorView: View {
    let app: AppModel
    @State private var model: EventEditorModel
    @State private var failure: EventEditError?
    @State private var asksToDiscard = false
    @State private var warnsOverrides = false
    /// The custom repeat screen is pushed.
    @State private var editsCustomRepeat = false
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss

    enum Field: Hashable { case title, people }

    static let reminders: [Int?] = [nil, 0, 5, 15, 30, 60, 120, 1_440, 2_880, 10_080]

    init(app: AppModel, request: EventEditorRequest) {
        self.app = app
        _model = State(
            initialValue: request.draft
                ?? EventEditorModel(
                    app: app, editing: request.editing, day: request.day, start: request.start, scope: request.scope))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                let reading = model.editing != nil && !model.loaded
                ZStack {
                    if reading {
                        // The event is being read from the engine.
                        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        form
                    }
                }
                .overlay { WaitIndicator(reading || model.isSaving) }
            }
            .background(Theme.drawerBackground)
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .navigationDestination(isPresented: $editsCustomRepeat) { customRepeatScreen }
        }
        .modifier(
            EditorDialogs(model: model, asksToDiscard: $asksToDiscard, warnsOverrides: $warnsOverrides) { save() })
        .onAppear { if model.isNew { focus = .title } }
        // The Mac's Quit asks about what is typed here and not saved.
        .onAppear { app.editorOpened(model) }
        .onDisappear { app.editorClosed(model) }
        // A draft from the quick event is loaded and keeps its calendar.
        .task { if !model.loaded { await model.load() } }
        // The engine says whether the calendar holds the repeat, again as the repeat or its start changes.
        .task(id: model.ruleCheck) { if model.loaded { await model.checkRule() } }
    }

    private var form: some View {
        Form {
            if let failure { ProblemBanner(text: Self.message(failure)) }
            if model.loadFailed { ProblemBanner(text: L10n.string("The calendar couldn't be read. Try again.")) }
            if model.isOverLimits {
                ProblemBanner(
                    text: L10n.string("This calendar can't hold this repeat. Choose one from the list."))
            }
            titleSection
            timeSection
            detailsSection
            Section {
                TextField(text: $model.details.notes, axis: .vertical) { Text(ui: "Notes") }
                    .lineLimit(4...12)
                    .accessibilityIdentifier("editor.notes")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Header

    private var header: some View {
        EditorHeader(
            close: { if model.hasChanges { asksToDiscard = true } else { dismiss() } },
            confirm: { attemptSave() }, confirmEnabled: model.canSave,
            closeIdentifier: "editor.close", confirmIdentifier: "editor.save",
            middle: { EventCalendarPicker(model: model) }
        )
    }

    // MARK: - Fields

    private var titleSection: some View {
        Section {
            HStack(spacing: 12) {
                Circle()
                    .fill(Color(calendar: model.chosen?.calendar.colorValue ?? 0x8A8F98))
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
                TextField(text: $model.details.title) { Text(ui: "Title") }
                    .font(.title3)
                    .focused($focus, equals: .title)
                    .accessibilityIdentifier("editor.title")
            }
            RecipientField(
                label: "People", addresses: $model.people, typing: $model.typing, focus: $focus, field: .people,
                identifierPrefix: "editor")
                .padding(.leading, -20)
            if model.offersOrganizer, let account = model.chosen?.account {
                // Who the invitations come from: the account's own address or one of its extra ones.
                Picker(selection: $model.organizer) {
                    Text(verbatim: account.email).tag("")
                    ForEach(model.organizers, id: \.self) { Text(verbatim: $0).tag($0) }
                } label: {
                    Text(ui: "From")
                }
                .accessibilityIdentifier("editor.from")
            }
            if model.morePeople > 0 {
                // Not listed, and kept as they are whatever the people above become.
                Text(String(localized: "\(model.morePeople) more guests", bundle: .module))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("editor.morePeople")
            }
            ForEach(suggestions, id: \.email) { person in
                Button {
                    model.people.append(person)
                    model.typing = ""
                } label: {
                    HStack(spacing: 12) {
                        Avatar(name: person.name, email: person.email, size: 30)
                        Text(verbatim: person.name ?? person.email).foregroundStyle(.primary)
                    }
                }
            }
        }
    }

    private var suggestions: [Address] {
        guard focus == .people else { return [] }
        return model.suggestions(for: model.typing)
    }

    private var timeSection: some View {
        Section {
            Toggle(isOn: $model.isAllDay) { ModuleLabel("All day", systemImage: Icons.calendar) }
                .accessibilityIdentifier("editor.allDay")
            #if os(macOS)
            MacEventTimes(model: model)
            #else
            PhoneEventTimes(model: model)
            #endif
            if !model.isAllDay {
                NavigationLink {
                    ZonePicker(zone: $model.zone)
                } label: {
                    LabeledContent {
                        Text(verbatim: Self.zoneName(model.zone))
                    } label: {
                        ModuleLabel("Time zone", systemImage: Icons.timeZone)
                    }
                }
                .accessibilityIdentifier("editor.zone")
            }
        } footer: {
            if model.endsBeforeStart { Text(ui: "The event ends before it starts.").foregroundStyle(Theme.delete) }
        }
    }

    private var detailsSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: Icons.place).foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
                TextField(text: $model.details.place) { Text(ui: "Place") }
                    .accessibilityIdentifier("editor.place")
            }
            Picker(selection: $model.details.reminder) {
                ForEach(Self.reminderChoices(current: model.details.reminder), id: \.self) { minutes in
                    Text(verbatim: reminderText(minutes)).tag(minutes)
                }
            } label: {
                ModuleLabel("Reminder", systemImage: Icons.reminder)
            }
            .accessibilityIdentifier("editor.reminder")
            if model.editsRule { repeatRows }
            showAsPicker
            Toggle(isOn: $model.details.isPrivate) { ModuleLabel("Private", systemImage: Icons.privateEvent) }
                .accessibilityIdentifier("editor.private")
        }
    }

}

// MARK: - Length, repeat and Show as

extension EventEditorView {
    /// The presets and Custom; a rule the custom screen shows has a row of its own that opens it.
    @ViewBuilder private var repeatRows: some View {
        RepeatPicker(
            choice: $model.repeatChoice, canOpenCustom: model.customRepeat != nil,
            opensCustom: {
                editsCustomRepeat = model.openCustom() != nil
            })
        if model.repeatChoice == .custom, model.customRepeat != nil {
            Button { editsCustomRepeat = true } label: {
                LabeledContent {
                    Image(systemName: Icons.folded).foregroundStyle(Theme.secondaryText)
                } label: {
                    Text(verbatim: EventText.repeats(model.savedRule, calendar: model.phone))
                        .foregroundStyle(.primary)
                }
            }
            .accessibilityIdentifier("editor.customRepeat")
        }
    }

    @ViewBuilder private var customRepeatScreen: some View {
        if let pattern = model.customRepeat {
            CustomRepeatView(
                pattern: Binding(get: { model.customRepeat ?? pattern }, set: { model.customRepeat = $0 }),
                start: model.start, phone: model.phone)
        }
    }

    private var showAsPicker: some View {
        Picker(selection: $model.details.showAs) {
            ForEach(ShowAs.allCases, id: \.self) { choice in
                Text(ui: Self.title(choice)).tag(choice)
            }
        } label: {
            ModuleLabel("Show as", systemImage: Icons.showAs)
        }
        .accessibilityIdentifier("editor.showAs")
    }

    static func title(_ showAs: ShowAs) -> LocalizedStringKey {
        switch showAs {
        case .busy: "Busy"
        case .free: "Free"
        case .tentative: "Tentative"
        case .away: "Away"
        }
    }

    /// The reminders offered: the usual ones, and the event's own when it is another.
    static func reminderChoices(current: Int?) -> [Int?] {
        reminders.contains(current) ? reminders : reminders + [current]
    }

    private func reminderText(_ minutes: Int?) -> String {
        guard let minutes else { return L10n.string("None") }
        return EventText.reminder(minutes, locale: model.phone.locale ?? .current)
    }

    static func zoneName(_ zone: TimeZone) -> String {
        zone.localizedName(for: .generic, locale: .current) ?? zone.identifier
    }

    // MARK: - Saving

    private func attemptSave() {
        // An address still being typed is one of the people.
        let (found, _) = RecipientParser.split(model.typing, as: Address.self)
        if !found.isEmpty {
            model.people += found
            model.typing = ""
        }
        if model.dropsOverrides { warnsOverrides = true } else { save() }
    }

    private func save() {
        Task {
            do throws(EventEditError) {
                _ = try await model.save(scope: model.scope)
                dismiss()
            } catch {
                failure = error
            }
        }
    }

    static func message(_ error: EventEditError) -> String {
        switch error {
        case .noCalendar: L10n.string("There is no calendar to put the event in.")
        case .endBeforeStart: L10n.string("The event ends before it starts.")
        case .store: L10n.string("The event couldn't be saved. Try again.")
        }
    }
}

/// The time zones, searchable; choosing one goes back.
struct ZonePicker: View {
    @Binding var zone: TimeZone
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    private static let identifiers = TimeZone.knownTimeZoneIdentifiers.sorted()

    var body: some View {
        List(Self.matching(search), id: \.self) { identifier in
            Button {
                if let picked = TimeZone(identifier: identifier) { zone = picked }
                dismiss()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: identifier.replacingOccurrences(of: "_", with: " ")).foregroundStyle(.primary)
                        if let name = TimeZone(identifier: identifier).map(EventEditorView.zoneName) {
                            Text(verbatim: name).font(.footnote).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    Spacer()
                    if identifier == zone.identifier { Image(systemName: Icons.confirm).foregroundStyle(Theme.accent) }
                }
            }
        }
        .searchable(text: $search)
        .navigationTitle(Text(ui: "Time zone"))
        .inlineNavigationTitle()
    }

    /// The zones a search finds, by identifier (spaces for underscores) or name; all for none.
    static func matching(_ search: String) -> [String] {
        let wanted = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !wanted.isEmpty else { return identifiers }
        return identifiers.filter { identifier in
            identifier.lowercased().replacingOccurrences(of: "_", with: " ").contains(wanted)
                || (TimeZone(identifier: identifier).map(EventEditorView.zoneName)?.lowercased().contains(wanted)
                    ?? false)
        }
    }
}
