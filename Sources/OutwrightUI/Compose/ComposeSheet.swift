// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// The compose sheet: the engine starts the message first (a reply's, forward's or draft's message
/// read, its body fetched when it isn't on the phone), then the message being written shows. When
/// the body can't be had, it says so and never opens a cut copy.
struct ComposeSheet: View {
    let app: AppModel
    let request: ComposeRequest
    @State private var phase = Phase.loading
    @Environment(\.dismiss) private var dismiss

    private enum Phase {
        case loading
        case ready(ComposeModel)
        case unavailable
    }

    var body: some View {
        // The spinner while the message is started stays a moment after it comes, over it.
        ZStack { phases }.overlay { WaitIndicator(isLoading) }
    }

    private var isLoading: Bool {
        if case .loading = phase { return true }
        return false
    }

    @ViewBuilder private var phases: some View {
        switch phase {
        case .ready(let model):
            ComposeView(app: app, model: model)
        case .unavailable:
            VStack(spacing: 0) {
                EditorHeader(close: { dismiss() }, confirm: nil, confirmEnabled: false, middle: { EmptyView() })
                Spacer()
                Text(ui: "This message couldn't be loaded.")
                    .font(.body)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
        case .loading:
            // ✕ is there while the engine starts the message, so a slow start never holds the owner.
            VStack(spacing: 0) {
                EditorHeader(close: { dismiss() }, confirm: nil, confirmEnabled: false, middle: { EmptyView() })
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
            .task {
                let language = Bundle.module.preferredLocalizations.first ?? "en"
                let started = await app.startCompose(request, locale: Locale(identifier: language))
                phase = started.map(Phase.ready) ?? .unavailable
            }
        }
    }
}
