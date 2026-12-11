// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// The handover's one screen, the first time the app opens after the upgrade onto its new engine:
/// what is happening (or that some of it could not be moved yet), and OK. Nothing is asked.
struct MovingToNewEngineView: View {
    let app: AppModel

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: Icons.newEngine)
                .font(.system(size: 52, weight: .regular))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text(ui: "Outwright has a new engine")
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            Group {
                if app.handover.screen == .notMoved {
                    Text(ui: """
                        Some of what you had couldn't be moved to the new engine yet. Outwright goes on with what it \
                        has and tries again the next time it opens.
                        """)
                } else {
                    Text(ui: """
                        Your accounts, keys and settings come along. Your mail, calendars and contacts are fetched \
                        again from your servers.
                        """)
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(Theme.secondaryText)
            if app.handover.screen == .moving {
                ProgressView().accessibilityIdentifier("handover.moving")
            }
            Spacer()
            Button {
                app.handover.seen()
            } label: {
                Text(ui: "OK").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("handover.ok")
        }
        .padding(24)
        .frame(maxWidth: 520)
        .interactiveDismissDisabled()
    }
}
