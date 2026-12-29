// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// Where Add account stands, which decides how it is left.
enum AddAccountPlacement {
    /// A sheet from the drawer's plus or an empty screen: Cancel closes it.
    case sheet
    /// The first account: nothing to go back to, so no Cancel.
    case firstRun
    /// A page of Settings: the back button leaves it.
    case pushed
}

/// Add account as a sheet or the first run's full screen, in a navigation stack of its own.
struct AddAccountSheet: View {
    let app: AppModel
    let placement: AddAccountPlacement

    var body: some View {
        NavigationStack {
            AddAccountView(app: app, placement: placement)
        }
        .interactiveDismissDisabled(placement == .firstRun && app.heldAccounts.isEmpty)
    }
}
