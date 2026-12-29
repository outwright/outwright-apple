// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI

/// A screen that sets something up: while it is open, and until the app comes to the front again,
/// nothing is asked or told (`AccountSetupModel.setupScreen`).
private struct CountsAsSetup: ViewModifier {
    let app: AppModel?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { app?.setup.setupScreen(id, isOpen: true) }
            .onDisappear { app?.setup.setupScreen(id, isOpen: false) }
    }
}

extension View {
    public func countsAsSetup(_ app: AppModel?) -> some View {
        modifier(CountsAsSetup(app: app))
    }
}
