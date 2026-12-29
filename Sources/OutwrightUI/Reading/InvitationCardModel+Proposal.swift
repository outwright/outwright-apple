// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// A guest's proposal of a new time on the card (a COUNTER), the organiser's refusal of the owner's
/// (a DECLINECOUNTER), and Propose a new time and Forward on an invitation. Whether a proposal is
/// current and what may be done are the engine's.
extension InvitationCardModel {
    /// What a COUNTER or a DECLINECOUNTER says; nil for any other message.
    var proposalHeadline: Headline? {
        guard let invitation else { return nil }
        switch invitation.method {
        case .counter:
            return .proposed(name: invitation.replyEmail.map { name(of: $0) } ?? "")
        case .declinecounter:
            if !organizer.isEmpty { return .proposalDeclined(name: organizer) }
            return .proposalDeclined(name: invitation.replyEmail.map { name(of: $0) } ?? "")
        case .request, .add, .cancel, .reply, .unknown:
            return nil
        }
    }

    /// The message is a guest's proposal of a new time for the owner's meeting.
    var isCounter: Bool { invitation?.method == .counter }

    /// The guest's proposal while it is current; nil once replaced, answered or made stale.
    var proposal: EventProposal? { isCounter ? invitation?.proposal : nil }

    /// Accept and Decline are offered: the proposal is current and the calendar holds the meeting.
    var proposalIsCurrent: Bool { proposal != nil && invitation?.event != nil }

    /// The proposed time as the card writes the meeting's, in the phone's zone.
    var proposalText: String { proposal.map { EventText.time($0, in: phone) } ?? "" }

    /// Propose a new time: an invitation the owner can answer whose organiser takes proposals.
    var canPropose: Bool { canAnswer && invitation?.event?.canPropose == true }

    /// Forward: an invitation the owner can answer goes on to new people.
    var canForward: Bool { canAnswer && invitation?.event?.canForward == true }

    /// Moves the meeting to the proposed time; the engine asks the owner first.
    func acceptProposal() async throws(InvitationError) {
        guard proposalIsCurrent, let target = proposalTarget else { return }
        try await change { client throws(ClientError) in
            _ = try await client.acceptProposal(target.event, occurrence: target.occurrence, guest: target.guest)
        }
    }

    /// Turns the proposed time down; the guest is told where it came by mail.
    func declineProposal() async throws(InvitationError) {
        guard proposalIsCurrent, let target = proposalTarget else { return }
        try await change { client throws(ClientError) in
            try await client.declineProposal(target.event, occurrence: target.occurrence, guest: target.guest)
        }
    }

    /// Proposes a new time with the answer that goes with it (`calendar.propose`).
    func propose(_ proposal: ProposeTimeModel) async throws(InvitationError) {
        guard let id = invitation?.event?.id, canPropose, proposal.canSend else { return }
        let times = proposal.sentTimes(phone: phone)
        let (occurrence, allDay, answer, note) = (
            proposal.scope.occurrence, proposal.allDay, proposal.answer, proposal.sentNote)
        try await change { client throws(ClientError) in
            try await client.propose(
                id, occurrence: occurrence, start: times.start, end: times.end, allDay: allDay, answer: answer,
                comment: note)
        }
    }

    /// The meeting, the occurrence and the guest a proposal's answer names.
    private var proposalTarget: ProposalTarget? {
        guard let id = invitation?.event?.id, let proposal,
            let guest = proposal.guest ?? invitation?.replyEmail
        else { return nil }
        return ProposalTarget(event: id, occurrence: proposal.occurrence, guest: guest)
    }
}

/// What an answer to a guest's proposal names.
private struct ProposalTarget: Sendable {
    let event: String
    let occurrence: String?
    let guest: String
}
