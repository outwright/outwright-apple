// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
public import AppKit

/// The menu bar's keys that are text keys too. A menu item's key is tried before the text being
/// typed in gets it, so Delete's ⌘⌫ (delete to the start of the line in every text field) would
/// delete the chosen message while the owner types in the search field or a sheet's field.
@MainActor public enum MacMenuKeys {
    /// The key that chose the menu item (`event`) goes to the text being typed in (`responder`),
    /// as it would with no menu item on it; true when the text took it. Chosen with the pointer, or
    /// with the focus elsewhere, the item does its own work.
    public static func keyBelongsToText(_ event: NSEvent?, responder: NSResponder?) -> Bool {
        guard let event, event.type == .keyDown, let text = responder as? NSTextView, text.isEditable else {
            return false
        }
        text.interpretKeyEvents([event])
        return true
    }
}
#endif
