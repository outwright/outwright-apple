// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
import OutwrightClient

/// What the Forward sheet holds: the people it goes to (chips, with the owner's known people
/// suggested) and, where the forward carries one, a note. An invitation goes on to them and they
/// answer its organiser; the owner's own event invites them (the engine's).
@Observable @MainActor
final class ForwardEventModel {
    @ObservationIgnored let event: String
    /// The note is offered: the forward carries it (the engine's `forward_note`).
    @ObservationIgnored let showsNote: Bool
    var people: [Address] = []
    var typing = ""
    var note = ""
    /// The people the owner knows, for the suggestions.
    @ObservationIgnored private var known: [OutwrightClient.MailAddress] = []

    @ObservationIgnored private let app: AppModel
    /// The event's account, whose people are suggested; nil for one of a subscribed calendar.
    @ObservationIgnored private let account: String?

    init(app: AppModel, event: CalendarEventRow) {
        self.app = app
        self.event = event.id
        account = event.account
        showsNote = event.forwardNote
    }

    /// Reads the people the owner knows as the event's account, for the suggestions.
    func load() async {
        let account = account
        known = await app.onEngine { client throws(ClientError) in try await client.people(account: account) } ?? []
    }

    /// People whose name or address starts with `prefix` (at a word), not those already added.
    func suggestions(for prefix: String) -> [Address] {
        let wanted = prefix.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return [] }
        let taken = Set(people.map { $0.email.lowercased() })
        return known.filter { person in
            !taken.contains(person.email.lowercased())
                && PeopleIndex.matches(name: person.name, email: person.email, wanted)
        }.prefix(8).map { Address(name: $0.name, email: $0.email) }
    }

    /// Who it goes to: the people added and those typed, each once.
    var recipients: [String] {
        var seen = Set<String>()
        let typed = RecipientParser.split(typing, as: Address.self).addresses
        return (people + typed).map(\.email).filter { seen.insert($0.lowercased()).inserted }
    }

    /// Send is offered: someone to send it to, and nothing typed that is not an address.
    var canSend: Bool {
        !recipients.isEmpty && RecipientParser.split(typing, as: Address.self).rest.isEmpty
    }

    /// Forwards it (`calendar.forward`); the owner confirms it through the engine.
    func send() async throws(InvitationError) {
        guard canSend else { return }
        let (event, to) = (event, recipients)
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let comment = showsNote && !trimmed.isEmpty ? String(trimmed.prefix(ProposeTimeModel.maxNote)) : nil
        let sent = await app.onEngineResult { client throws(ClientError) in
            try await client.forward(event, to: to, comment: comment)
        }
        if case .failure(let error) = sent { throw InvitationError(error) }
    }
}
