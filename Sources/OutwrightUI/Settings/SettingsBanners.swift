// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// The lines at the top of Settings: a change that was not saved (where `notSaved`), then the
/// modules' (`Modules.settingsBanners`), each while it has something to say.
struct SettingsBanners: View {
    let app: AppModel
    var notSaved = true

    var body: some View {
        VStack(spacing: 0) {
            if notSaved { NotSavedBanner(app: app) }
            ForEach(Array(app.modules.settingsBanners.enumerated()), id: \.offset) { _, module in
                module.banner()
            }
        }
    }
}

/// The first run while the modules bring the setup back (`AppModel.firstRunRestore`): their screen,
/// and Done once it is back.
struct FirstRunRestoreCover: View {
    let app: AppModel

    var body: some View {
        NavigationStack {
            (app.modules.firstRunRestore?.screen(restored: app.firstRunRestore == .restored) ?? AnyView(EmptyView()))
                .toolbar {
                    if app.firstRunRestore == .restored {
                        ToolbarItem(placement: .confirmationAction) {
                            Button { app.firstRunRestore = nil } label: { Text(ui: "Done") }
                        }
                    }
                }
        }
        .interactiveDismissDisabled(app.firstRunRestore == .restoring)
    }
}

extension View {
    /// The first run's restore over everything while it runs, and until the owner closes it.
    func firstRunRestoreCover(_ app: AppModel) -> some View {
        screenCover(
            isPresented: Binding(
                get: { app.firstRunRestore != nil && app.firstRunRestoreShown },
                set: { if !$0, app.firstRunRestore == .restored { app.firstRunRestore = nil } }),
            onDismiss: { app.firstRunRestoreClosed() },
            content: { FirstRunRestoreCover(app: app).sheetSize(.form) })
    }
}
