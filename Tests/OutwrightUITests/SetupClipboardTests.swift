// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// A clipboard in memory, one that expires what it is given by itself (the phone's) or not (the Mac's).
@MainActor
private final class MemoryClipboard: TextClipboard {
    let expiresByItself: Bool
    private(set) var changeCount = 0
    private(set) var contents: String?
    private(set) var concealed = false

    init(expiresByItself: Bool) { self.expiresByItself = expiresByItself }

    func setText(_ text: String, expires: Date, localOnly: Bool) {
        changeCount += 1
        contents = text
        concealed = localOnly
    }

    func text() -> String? { contents }

    func clearContents() {
        changeCount += 1
        contents = nil
    }

    /// Someone else copies something.
    func copiedElsewhere(_ text: String) {
        changeCount += 1
        contents = text
    }
}

@MainActor @Suite struct SetupClipboardTests {
    private let expiry = Date(timeIntervalSince1970: 1_000)

    @Test func aCopiedCodeIsOnTheClipboard() {
        let board = MemoryClipboard(expiresByItself: false)
        _ = SetupClipboard(board: board).copy("code-1", until: expiry)
        #expect(board.text() == "code-1")
        #expect(SetupClipboard(board: board).pasted() == "code-1")
    }

    /// The Mac's clipboard keeps what it is given: the copy is cleared once it expires.
    @Test func whatTheClipboardKeepsIsClearedWhenItExpires() {
        let board = MemoryClipboard(expiresByItself: false)
        let clipboard = SetupClipboard(board: board)
        let copy = clipboard.copy("words", until: expiry, localOnly: true)
        #expect(board.concealed)
        clipboard.expire(copy)
        #expect(board.text() == nil)
    }

    /// What the owner copied since is never cleared.
    @Test func somethingCopiedSinceIsLeftAlone() {
        let board = MemoryClipboard(expiresByItself: false)
        let clipboard = SetupClipboard(board: board)
        let copy = clipboard.copy("words", until: expiry)
        board.copiedElsewhere("the owner's")
        clipboard.expire(copy)
        #expect(board.text() == "the owner's")
    }

    /// The phone's clipboard expires the copy itself: nothing is cleared by hand.
    @Test func aClipboardThatExpiresByItselfIsNotCleared() {
        let board = MemoryClipboard(expiresByItself: true)
        let clipboard = SetupClipboard(board: board)
        let copy = clipboard.copy("words", until: expiry)
        let before = board.changeCount
        clipboard.expire(copy)
        #expect(board.changeCount == before)
    }

    /// The passphrase stays on this Mac (never Universal Clipboard), and a copy not yet expired is
    /// cleared when the app quits; a code that may go to another device is not kept to this one.
    @Test func testPassphraseCopiedCurrentHostOnly() {
        #if !canImport(UIKit) && canImport(AppKit)
            let pasteboard = RecordingPasteboard()
            let system = SystemClipboard(pasteboard: pasteboard)
            system.setText("words", expires: expiry, localOnly: true)
            #expect(pasteboard.prepared == [.currentHostOnly])
            system.setText("code", expires: expiry, localOnly: false)
            #expect(pasteboard.prepared == [.currentHostOnly, []])
        #endif
        let board = MemoryClipboard(expiresByItself: false)
        SetupClipboard(board: board).copyExpiring("words", until: Date.now.addingTimeInterval(600), localOnly: true)
        SetupClipboard.expireOutstanding()
        #expect(board.text() == nil)
    }
}

#if !canImport(UIKit) && canImport(AppKit)
    import AppKit

    /// A pasteboard that keeps what it was told.
    @MainActor
    private final class RecordingPasteboard: SystemPasteboard {
        private(set) var prepared: [NSPasteboard.ContentsOptions] = []
        private(set) var changeCount = 0
        private var strings: [NSPasteboard.PasteboardType: String] = [:]

        @discardableResult
        func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int {
            prepared.append(options)
            strings = [:]
            changeCount += 1
            return changeCount
        }

        @discardableResult
        func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
            strings[type] = string
            return true
        }

        func string(forType type: NSPasteboard.PasteboardType) -> String? { strings[type] }

        @discardableResult
        func clearContents() -> Int {
            strings = [:]
            changeCount += 1
            return changeCount
        }
    }
#endif
