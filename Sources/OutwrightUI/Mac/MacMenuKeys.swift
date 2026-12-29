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

    /// A menu item whose key is a text key too (`keyBelongsToText`), chosen: its own work, unless
    /// the text being typed in takes the key, in a text view or in a field of a message's page (which
    /// is asked what has its focus first).
    public static func route(_ event: NSEvent?, responder: NSResponder?, otherwise: @escaping @MainActor () -> Void) {
        guard !keyBelongsToText(event, responder: responder) else { return }
        guard let event, event.type == .keyDown, let page = responder as? any MacTypingResponder else {
            otherwise()
            return
        }
        page.whenTyping(event, otherwise: otherwise)
    }
}

/// What a message's page is when it has the focus: it says whether one of its fields does, and
/// types a key there if so.
@MainActor public protocol MacTypingResponder: AnyObject {
    /// `event` typed in the field of the page that has the focus; with none, `otherwise`.
    func whenTyping(_ event: NSEvent, otherwise: @escaping @MainActor () -> Void)
}
#endif
