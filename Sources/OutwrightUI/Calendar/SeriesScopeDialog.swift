// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// What the owner is about to do to a repeating event, before choosing what it is for.
enum SeriesAction: Identifiable {
    case edit, delete, propose
    var id: Self { self }
}

/// Asks whether an edit, a delete or a proposal of a new time is for this occurrence ("This event")
/// or the whole series.
struct SeriesScopeDialog: ViewModifier {
    @Binding var action: SeriesAction?
    /// The occurrence's own scope.
    let occurrence: EventScope?
    let choose: (SeriesAction, EventScope) -> Void

    func body(content: Content) -> some View {
        content.closesForQuit(isPresented).confirmationDialog(
            title, isPresented: isPresented, titleVisibility: .visible, presenting: action
        ) { action in
            if let occurrence {
                Button(role: action == .delete ? .destructive : nil) { choose(action, occurrence) } label: {
                    Text(ui: action == .delete ? "Delete this event" : "This event")
                }
                .accessibilityIdentifier("scope.occurrence")
            }
            Button(role: action == .delete ? .destructive : nil) { choose(action, .event) } label: {
                Text(ui: action == .delete ? "Delete all events in the series" : "All events in the series")
            }
            .accessibilityIdentifier("scope.series")
            Button(role: .cancel) {} label: { Text(ui: "Cancel") }
        } message: { action in
            switch action {
            case .delete: Text(ui: "This event repeats.")
            case .edit: Text(ui: "This event repeats. What should the change be for?")
            case .propose: Text(ui: "This event repeats. What is the new time for?")
            }
        }
    }

    private var title: Text {
        switch action {
        case .delete: Text(ui: "Delete a repeating event")
        case .propose: Text(ui: "Propose a new time")
        case .edit, nil: Text(ui: "Change a repeating event")
        }
    }

    private var isPresented: Binding<Bool> {
        Binding { action != nil } set: { if !$0 { action = nil } }
    }
}

extension View {
    func seriesScopeDialog(
        _ action: Binding<SeriesAction?>, occurrence: EventScope?, choose: @escaping (SeriesAction, EventScope) -> Void
    ) -> some View {
        modifier(SeriesScopeDialog(action: action, occurrence: occurrence, choose: choose))
    }
}
