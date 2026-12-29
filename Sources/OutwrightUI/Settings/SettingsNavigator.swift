// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import Observation
import SwiftUI

/// The pages open in a settings window, as the Mac's System Settings has them: each opens in place of
/// the one before, ‹ goes back and › forward again (`PageHistory`), and choosing another part starts
/// it afresh. A page that can't be left (`held`, a restore under way) greys out ‹.
@MainActor @Observable public final class SettingsNavigator {
    private(set) var history = PageHistory<UUID>()
    /// Each page's view, kept while it is open or ahead, so › brings the same page back.
    @ObservationIgnored private var pages: [UUID: () -> AnyView] = [:]
    /// The page shown can't be left now.
    var held = false

    public init() {}

    var canGoBack: Bool { history.canGoBack && !held }
    var canGoForward: Bool { history.canGoForward && !held }

    /// Opens `page` in place of the one shown.
    func open(_ page: @escaping () -> AnyView) {
        let id = UUID()
        pages[id] = page
        history.open(id)
        forget()
    }

    func back() {
        guard canGoBack else { return }
        history.back()
    }

    func forward() {
        guard canGoForward else { return }
        history.forward()
    }

    /// Another part chosen: its own page, nothing open on it.
    func reset() {
        history.reset()
        held = false
        forget()
    }

    /// The navigation stack's path, as the stack reads and sets it.
    var path: Binding<[UUID]> {
        Binding(get: { self.history.path }, set: { shown in
            self.history.shown(shown)
            self.forget()
        })
    }

    /// The page opened as `id`; nothing for one no longer kept.
    func page(_ id: UUID) -> AnyView {
        pages[id]?() ?? AnyView(EmptyView())
    }

    /// Drops the views of pages neither open nor ahead.
    private func forget() {
        let kept = Set(history.path + history.ahead)
        pages = pages.filter { kept.contains($0.key) }
    }
}
