// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Forward an event: the people it goes to (the recipient field, with the owner's known people
/// suggested) and, where the forward carries one, a note. Send forwards it; the engine asks the
/// owner first, and a refusal is said here.
struct ForwardEventSheet: View {
    @State var model: ForwardEventModel
    @State private var failure: InvitationError?
    @State private var sending = false
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss

    enum Field: Hashable { case to, note }

    init(app: AppModel, event: CalendarEventRow) {
        _model = State(initialValue: ForwardEventModel(app: app, event: event))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RecipientField(
                        label: "To", addresses: $model.people, typing: $model.typing, focus: $focus, field: .to,
                        identifierPrefix: "forward")
                        .padding(.leading, -20)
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
                if model.showsNote {
                    Section {
                        TextField(text: $model.note, axis: .vertical) { Text(ui: "Add a note…") }
                            .lineLimit(1...6)
                            .focused($focus, equals: .note)
                            .accessibilityIdentifier("forward.note")
                    }
                }
                if let failure {
                    Section { ProblemBanner(text: Self.message(failure)) }
                }
            }
            .navigationTitle(Text(ui: "Forward"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text(ui: "Cancel") }
                        .accessibilityIdentifier("forward.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: send) { Text(ui: "Send") }
                        .disabled(!model.canSend || sending)
                        .accessibilityIdentifier("forward.send")
                }
            }
            .task {
                await model.load()
                focus = .to
            }
        }
    }

    private var suggestions: [Address] {
        guard focus == .to else { return [] }
        return model.suggestions(for: model.typing)
    }

    static func message(_ failure: InvitationError) -> String {
        switch failure {
        case .noDraftsFolder: InvitationCard.message(failure)
        case .readOnly: L10n.string("This event can't be forwarded.")
        case .store: L10n.string("The event couldn't be forwarded. Try again.")
        }
    }

    private func send() {
        sending = true
        Task {
            do throws(InvitationError) {
                try await model.send()
                dismiss()
            } catch {
                failure = error
            }
            sending = false
        }
    }
}
