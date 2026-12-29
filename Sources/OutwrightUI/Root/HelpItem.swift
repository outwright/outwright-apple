// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI

/// Something a module adds to Help: a row in the iPhone's Settings › Help, an item in the Mac's Help
/// menu.
@MainActor public protocol HelpItem: AnyObject {
    /// Stable: the accessibility identifier, and the value the Mac's window is opened with.
    var id: String { get }
    var title: String { get }
    /// Whether Help offers it now; an item a module observes may come and go.
    var isShown: Bool { get }
    /// The screen it opens: in a sheet on the phone, in a window of its own on the Mac; `close` closes it.
    func content(app: AppModel, close: @escaping () -> Void) -> AnyView
}

extension HelpItem {
    public var isShown: Bool { true }
}

extension Modules {
    /// The items Help offers now, in their order.
    @MainActor public var shownHelpItems: [any HelpItem] { helpItems.filter(\.isShown) }

    /// The item registered with `id`; nil when none is.
    @MainActor public func helpItem(id: String) -> (any HelpItem)? { helpItems.first { $0.id == id } }
}

/// A help item's screen open in a sheet, by the item's id.
struct HelpItemSheet: Identifiable {
    let id: String
}
