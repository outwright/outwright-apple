// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// Proposals of a new time and Forward on the details: the guest proposes, the organiser accepts or
/// declines a guest's proposal, and either forwards. What is offered is the engine's.
extension EventDetailsModel {
    /// Propose a new time: an invitation the owner can answer whose organiser takes proposals.
    var canPropose: Bool { event?.canPropose ?? false }

    /// Forward: an invitation goes on to new people, the owner's own event invites them.
    var canForward: Bool { event?.canForward ?? false }

    /// The new time the owner proposed on this invitation, while it stands.
    var ownProposal: EventProposal? { event?.ownProposal }

    /// A guest's current proposals of a new time for the owner's meeting: the whole series' and the
    /// occurrence's; empty for none.
    func proposals(for email: String) -> [EventProposal] {
        let wanted = email.lowercased()
        return (event?.proposals ?? []).filter { $0.guest?.lowercased() == wanted }
    }

    /// The proposals of guests the details do not list (beyond the first 50), shown after them.
    var unlistedProposals: [EventProposal] {
        let listed = Set(attendees.map { $0.email.lowercased() })
        return (event?.proposals ?? []).filter { !listed.contains($0.guest?.lowercased() ?? "") }
    }

    /// A proposal's time as the details write the event's own, in the phone's zone.
    func proposalText(_ proposal: EventProposal) -> String {
        EventText.time(proposal, in: phone)
    }

    /// A guest's name as the meeting holds it, else their address.
    func guestName(_ email: String) -> String {
        let line = event?.attendees.first { $0.email.lowercased() == email.lowercased() }
        let name = line?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? email : name
    }

    /// The sheet for the whole event or the occurrence, from the meeting's own times.
    func proposeTime(scope: EventScope) -> ProposeTimeModel? {
        guard let event, canPropose else { return nil }
        return ProposeTimeModel(event: event, scope: scope, phone: phone)
    }

    /// Proposes the new time with the answer that goes with it (`calendar.propose`).
    func propose(_ proposal: ProposeTimeModel) async throws(InvitationError) {
        guard let id = event?.id, proposal.canSend else { return }
        let times = proposal.sentTimes(phone: phone)
        let (occurrence, allDay, answer, note) = (
            proposal.scope.occurrence, proposal.allDay, proposal.answer, proposal.sentNote)
        try await invitationChange { client throws(ClientError) in
            try await client.propose(
                id, occurrence: occurrence, start: times.start, end: times.end, allDay: allDay, answer: answer,
                comment: note)
        }
    }

    /// Moves the meeting to the guest's proposed time; the engine asks the owner first.
    func acceptProposal(_ proposal: EventProposal) async throws(InvitationError) {
        guard let id = event?.id, let guest = proposal.guest else { return }
        let occurrence = proposal.occurrence
        try await invitationChange { client throws(ClientError) in
            _ = try await client.acceptProposal(id, occurrence: occurrence, guest: guest)
        }
    }

    /// Turns the guest's proposed time down; the guest is told where it came by mail.
    func declineProposal(_ proposal: EventProposal) async throws(InvitationError) {
        guard let id = event?.id, let guest = proposal.guest else { return }
        let occurrence = proposal.occurrence
        try await invitationChange { client throws(ClientError) in
            try await client.declineProposal(id, occurrence: occurrence, guest: guest)
        }
    }
}

extension EventText {
    /// A proposed time as an event's time is written, in the phone's zone.
    static func time(_ proposal: EventProposal, in phone: Calendar) -> String {
        var row = CalendarEventRow(
            id: "", calendar: "", start: proposal.start, end: proposal.end, allDay: proposal.allDay)
        row.startDay = proposal.startDay
        row.endDay = proposal.endDay
        return time(row, in: phone)
    }
}
