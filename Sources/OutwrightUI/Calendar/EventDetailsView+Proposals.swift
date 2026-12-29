// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Propose a new time, the guests' proposals with Accept and Decline, the owner's own proposal, and
/// Forward, on the event's details. What is offered is the engine's; it asks the owner before
/// anything is sent.
extension EventDetailsView {
    /// The sheets the details open: Propose a new time and Forward.
    func proposalSheets(_ content: some View) -> some View {
        content
            .sheet(isPresented: Binding { proposing != nil } set: { if !$0 { proposing = nil } }) {
                if let proposing {
                    ProposeTimeSheet(model: proposing, phone: model.phone) { sent in
                        answering { () async throws(InvitationError) in try await model.propose(sent) }
                    }
                }
            }
            .sheet(isPresented: $forwarding, onDismiss: { Task { await model.reload() } }, content: {
                if let event = model.event { ForwardEventSheet(app: app, event: event) }
            })
    }

    /// Opens Propose a new time: for one occurrence of a series it first asks what it is for.
    func openPropose() {
        if model.occurrenceScope != nil {
            seriesAction = .propose
        } else {
            proposing = model.proposeTime(scope: .event)
        }
    }

    /// Under the answers: Propose a new time, and the time the owner proposed, or its refusal.
    @ViewBuilder var proposeRow: some View {
        if model.canPropose {
            Button(action: openPropose) {
                Label { Text(ui: "Propose a new time") } icon: { Image(systemName: Icons.time) }
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.bordered)
            .tint(Theme.secondaryText)
            .accessibilityIdentifier("propose.open")
        }
        if let own = model.ownProposal {
            Group {
                if own.declined, let organizer = model.organizer {
                    Text(ui: "\(organizer) declined your proposed time")
                } else if own.declined {
                    Text(ui: "The organiser declined your proposed time")
                } else {
                    Text(ui: "You proposed \(model.proposalText(own))")
                }
            }
            .font(.subheadline)
            .foregroundStyle(own.declined ? Theme.delete : Theme.secondaryText)
            .accessibilityIdentifier("event.ownProposal")
        }
    }

    /// A guest's proposal under their name: the time, the note, and Accept and Decline.
    func proposalLine(_ proposal: EventProposal, named: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if named, let guest = proposal.guest {
                Text(verbatim: model.guestName(guest)).lineLimit(1)
            }
            Text(ui: "Proposes \(model.proposalText(proposal))")
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .accessibilityIdentifier("proposal.time")
            if !proposal.note.isEmpty {
                Text(verbatim: String(proposal.note.prefix(ProposeTimeModel.maxNote)))
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(4)
            }
            HStack(spacing: 8) {
                Button {
                    answering { () async throws(InvitationError) in try await model.acceptProposal(proposal) }
                } label: {
                    Text(ui: "Accept").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Theme.success)
                .accessibilityIdentifier("proposal.accept")
                Button {
                    answering { () async throws(InvitationError) in try await model.declineProposal(proposal) }
                } label: {
                    Text(ui: "Decline").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Theme.delete)
                .accessibilityIdentifier("proposal.decline")
            }
        }
        .padding(.leading, 28)
    }

    /// Forward: an invitation goes on to new people, the owner's own event invites them.
    @ViewBuilder var forwardButton: some View {
        if model.canForward {
            Button { forwarding = true } label: {
                Label { Text(ui: "Forward") } icon: { Image(systemName: Icons.forward) }
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .tint(Theme.accent)
            .accessibilityIdentifier("forward.open")
        }
    }
}
