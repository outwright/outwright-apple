// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import AppKit
import Testing

@testable import OutwrightUI

/// ⌘⌫ is the menu's Delete and the text's delete to the start of the line.
@MainActor @Suite struct MacMenuKeysTests {
    private func commandBackspace(_ window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{7f}",
            charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)
    }

    private func window() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test func commandBackspaceWhileTypingDeletesTextNotMail() throws {
        let window = window()
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        window.contentView = text
        text.string = "lunch on friday"
        text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
        let key = try #require(commandBackspace(window))
        #expect(MacMenuKeys.keyBelongsToText(key, responder: text))
        #expect(text.string.isEmpty)
    }

    @Test func commandBackspaceOnTheListDeletesMail() throws {
        let window = window()
        let list = NSTableView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        window.contentView = list
        let key = try #require(commandBackspace(window))
        #expect(!MacMenuKeys.keyBelongsToText(key, responder: list))
        #expect(!MacMenuKeys.keyBelongsToText(key, responder: nil))
    }

    @Test func deleteChosenWithThePointerDeletesMailWhileTyping() throws {
        let window = window()
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        window.contentView = text
        text.string = "lunch"
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        #expect(!MacMenuKeys.keyBelongsToText(click, responder: text))
        #expect(text.string == "lunch")
    }
}
#endif
