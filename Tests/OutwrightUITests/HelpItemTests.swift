// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI
import Testing

@testable import OutwrightUI

@MainActor private final class TestHelpItem: HelpItem {
    let id: String
    let title: String

    init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    func content(app: AppModel, close: @escaping () -> Void) -> AnyView { AnyView(EmptyView()) }
}

@MainActor @Suite struct HelpItemTests {
    /// The Mac's Help menu opens an item's window by its id: the window finds the item again by it.
    @Test func aRegisteredItemIsFoundByItsID() {
        var modules = Modules()
        modules.helpItems = [TestHelpItem(id: "first", title: "First"), TestHelpItem(id: "second", title: "Second")]
        #expect(modules.helpItem(id: "second")?.title == "Second")
        #expect(modules.helpItem(id: "third") == nil)
    }
}
