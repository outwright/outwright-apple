// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// A change kept as its settings page closed was not saved (`SettingsModel.notSaved`): said where the
/// owner now is, over Settings and over the mail, until tapped away.
struct NotSavedBanner: View {
    let app: AppModel

    var body: some View {
        if app.settings.notSaved {
            Button { app.settings.notSaved = false } label: {
                ProblemBanner(text: L10n.string(DeviceKind.naming("The change couldn't be saved on this phone.")))
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text(ui: "Tap to dismiss"))
        }
    }
}
