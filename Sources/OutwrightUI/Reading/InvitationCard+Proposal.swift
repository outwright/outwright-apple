// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// The card's proposal parts: a guest's proposal of a new time with Accept and Decline (or that it is
/// no longer current), and on an invitation Propose a new time and Forward. What is offered is the
/// engine's; it asks the owner before anything is sent.
extension InvitationCard {
    /// The sheets the card opens, and the question whether a proposal is for the occurrence or all.
    func proposalSheets(_ content: some View) -> some View {
        content
            .seriesScopeDialog($seriesAction, occurrence: occurrenceScope) { _, scope in
                openPropose(scope)
            }
            .sheet(isPresented: Binding { proposing != nil } set: { if !$0 { proposing = nil } }) {
                if let proposing {
                    ProposeTimeSheet(model: proposing, phone: model.phone) { sent in
                        attempt { () async throws(InvitationError) in try await model.propose(sent) }
                    }
                }
            }
            .sheet(isPresented: $forwarding) {
                if let event = model.event { ForwardEventSheet(app: app, event: event) }
            }
    }

    private func openPropose(_ scope: EventScope) {
        guard let event = model.event else { return }
        proposing = ProposeTimeModel(event: event, scope: scope, phone: model.phone)
    }

    @ViewBuilder var proposalPart: some View {
        if model.isCounter {
            counterPart
        } else if model.canPropose || model.canForward {
            HStack(spacing: 8) {
                if model.canPropose {
                    Button {
                        if occurrenceScope != nil { seriesAction = .propose } else { openPropose(.event) }
                    } label: {
                        Label { Text(ui: "Propose a new time") } icon: { Image(systemName: Icons.time) }
                            .font(.subheadline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.secondaryText)
                    .accessibilityIdentifier("propose.open")
                }
                if model.canForward {
                    Button { forwarding = true } label: {
                        Label { Text(ui: "Forward") } icon: { Image(systemName: Icons.forward) }
                            .font(.subheadline)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.secondaryText)
                    .accessibilityIdentifier("forward.open")
                }
            }
        }
    }

    /// The guest's proposal beside the meeting's current time, its note, and Accept and Decline; or,
    /// once it is not current, that alone.
    @ViewBuilder private var counterPart: some View {
        if let proposal = model.proposal, model.proposalIsCurrent {
            VStack(alignment: .leading, spacing: 8) {
                labelled("Proposed time", model.proposalText).accessibilityIdentifier("proposal.time")
                labelled("Current time", model.timeText)
                if !proposal.note.isEmpty {
                    Text(verbatim: String(proposal.note.prefix(ProposeTimeModel.maxNote)))
                        .font(.subheadline)
                        .lineLimit(6)
                }
                HStack(spacing: 8) {
                    Button {
                        attempt { () async throws(InvitationError) in try await model.acceptProposal() }
                    } label: {
                        Text(ui: "Accept").frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.success)
                    .accessibilityIdentifier("proposal.accept")
                    Button {
                        attempt { () async throws(InvitationError) in try await model.declineProposal() }
                    } label: {
                        Text(ui: "Decline").frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.delete)
                    .accessibilityIdentifier("proposal.decline")
                }
            }
        } else {
            Text(ui: "This proposal is no longer current.")
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .accessibilityIdentifier("proposal.stale")
        }
    }

    private func labelled(_ label: LocalizedStringKey, _ time: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(ui: label).font(.caption).foregroundStyle(Theme.secondaryText)
            Text(verbatim: time).font(.subheadline)
        }
    }
}
