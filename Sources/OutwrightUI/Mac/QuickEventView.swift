// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import OutwrightClient
import SwiftUI

/// The Mac's quick event, beside the slot clicked as in Outlook: the calendar, the title, the people,
/// all day, the day and times, the place and notes; More options goes on in the full editor with what
/// is typed, Discard asks first when something is, Save saves.
struct QuickEventView: View {
    let app: AppModel
    /// The draft, held by the app (`QuickEventRequest`) so it outlives this view.
    @Bindable var model: EventEditorModel
    @State private var failure: EventEditError?
    @State private var asksToDiscard = false
    @State private var warnsOverrides = false
    @FocusState private var focus: Field?

    enum Field: Hashable { case title, people }

    init(app: AppModel, request: QuickEventRequest) {
        self.app = app
        model = request.draft
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                EventCalendarPicker(model: model)
                Spacer()
                Button(action: moreOptions) {
                    Image(systemName: Icons.expand)
                }
                .buttonStyle(.borderless)
                .help(Text(ui: "More options"))
                .accessibilityLabel(Text(ui: "More options"))
            }
            .padding(12)
            Divider()
            form
            Divider()
            footer
        }
        .frame(width: 400)
        .modifier(EditorDialogs(model: model, asksToDiscard: $asksToDiscard, warnsOverrides: $warnsOverrides) {
            save()
        })
        .onExitCommand(perform: close)
        .onAppear { focus = .title }
        .task { if !model.loaded { await model.load() } }
    }

    private var form: some View {
        Form {
            if let failure { ProblemBanner(text: EventEditorView.message(failure)) }
            TextField(text: $model.details.title) { Text(ui: "Title") }
                .font(.title3)
                .focused($focus, equals: .title)
                .accessibilityIdentifier("quickEvent.title")
            RecipientField(
                label: "People", addresses: $model.people, typing: $model.typing, focus: $focus, field: .people,
                identifierPrefix: "quickEvent")
            ForEach(suggestions, id: \.email) { person in
                Button {
                    model.people.append(person)
                    model.typing = ""
                } label: {
                    HStack(spacing: 8) {
                        Avatar(name: person.name, email: person.email, size: 22)
                        Text(verbatim: person.name ?? person.email).foregroundStyle(.primary)
                    }
                }
                .buttonStyle(.plain)
            }
            Toggle(isOn: $model.isAllDay) { ModuleLabel("All day", systemImage: Icons.calendar) }
                .accessibilityIdentifier("quickEvent.allDay")
            MacEventTimes(model: model)
            if model.endsBeforeStart {
                Text(ui: "The event ends before it starts.").foregroundStyle(Theme.delete)
            }
            TextField(text: $model.details.place) { Text(ui: "Place") }
                .accessibilityIdentifier("quickEvent.place")
            TextField(text: $model.details.notes, axis: .vertical) { Text(ui: "Notes") }
                .lineLimit(2...6)
                .accessibilityIdentifier("quickEvent.notes")
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        HStack {
            Button(action: moreOptions) { Text(ui: "More options") }
                .buttonStyle(.link)
                .accessibilityIdentifier("quickEvent.moreOptions")
            Spacer()
            // Esc too, also from a text field, which keeps Esc from the view's own exit command.
            Button(action: close) { Text(ui: "Discard") }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("quickEvent.discard")
            Button(action: attemptSave) { Text(ui: "Save") }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSave)
                .accessibilityIdentifier("quickEvent.save")
        }
        .padding(12)
    }

    private var suggestions: [Address] {
        guard focus == .people else { return [] }
        return model.suggestions(for: model.typing)
    }

    /// An address still being typed is one of the people.
    private func takeTyped() {
        let (found, _) = RecipientParser.split(model.typing, as: Address.self)
        if !found.isEmpty {
            model.people += found
            model.typing = ""
        }
    }

    private func close() {
        if model.hasChanges { asksToDiscard = true } else { app.closeQuickEvent() }
    }

    private func moreOptions() {
        takeTyped()
        app.moreOptions(model)
    }

    private func attemptSave() {
        takeTyped()
        save()
    }

    private func save() {
        Task {
            do throws(EventEditError) {
                _ = try await model.save(scope: .event)
                app.closeQuickEvent()
            } catch {
                failure = error
            }
        }
    }
}

/// The slot clicked holds a "New event" block while the quick event is open beside it.
struct QuickEventPlaceholder: View {
    let app: AppModel
    let request: QuickEventRequest

    var body: some View {
        Text(ui: "New event")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.accent))
            .modifier(QuickEventPopover(app: app, request: request))
            // The calendar moved on (another week, view or tab): the work goes on in the editor.
            .onDisappear { if app.quickEvent?.id == request.id { app.quickEventLeftView() } }
    }
}

/// Shows the quick event beside the view while it is open.
struct QuickEventPopover: ViewModifier {
    let app: AppModel
    let request: QuickEventRequest

    func body(content: Content) -> some View {
        content.popover(
            isPresented: Binding(
                get: { app.quickEvent?.id == request.id },
                set: { shown in if !shown, app.quickEvent?.id == request.id { app.closeQuickEvent() } }),
            arrowEdge: .trailing
        ) {
            QuickEventView(app: app, request: request)
        }
    }
}
#endif
