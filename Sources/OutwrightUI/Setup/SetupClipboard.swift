// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

#if canImport(UIKit)
    import UIKit
    import UniformTypeIdentifiers
#elseif canImport(AppKit)
    import AppKit
#endif

/// The system clipboard as the setup screens use it: plain text in and out.
@MainActor
protocol TextClipboard: AnyObject {
    /// Moves on with every change of the clipboard, ours or anyone's.
    var changeCount: Int { get }
    /// Whether the clipboard itself drops what it was given once it expires (the phone's does).
    var expiresByItself: Bool { get }
    /// Puts `text` on the clipboard until `expires`.
    func setText(_ text: String, expires: Date)
    func text() -> String?
    func clearContents()
}

/// A setup's pairing code on the clipboard: copied until it expires, and on a clipboard that keeps
/// what it is given (the Mac's), cleared then, unless something else was copied since.
@MainActor
struct SetupClipboard {
    /// One copy: the clipboard as it stood once it was made.
    struct Copy: Sendable, Equatable {
        let changeCount: Int
    }

    let board: any TextClipboard

    init(board: any TextClipboard = SystemClipboard.shared) {
        self.board = board
    }

    /// Copies `text` until `expires`.
    @discardableResult
    func copy(_ text: String, until expires: Date) -> Copy {
        board.setText(text, expires: expires)
        return Copy(changeCount: board.changeCount)
    }

    /// The copy expired: it is cleared where the clipboard keeps it and nothing was copied since.
    func expire(_ copy: Copy) {
        guard !board.expiresByItself, board.changeCount == copy.changeCount else { return }
        board.clearContents()
    }

    /// The text on the clipboard, for a code pasted in; empty when there is none.
    func pasted() -> String {
        board.text() ?? ""
    }

    /// The copies made with `copyExpiring` not yet expired, with the clipboard each is on, so the
    /// app can clear them as it quits (`expireOutstanding`).
    private static var outstanding: [(board: any TextClipboard, copy: Copy)] = []

    /// Copies `text` and clears it again when it expires, or when the app quits before then.
    func copyExpiring(_ text: String, until expires: Date) {
        let copy = copy(text, until: expires)
        let board = board
        Self.outstanding.append((board, copy))
        let wait = max(0, expires.timeIntervalSinceNow)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(wait))
            expire(copy)
            Self.outstanding.removeAll { $0.board === board && $0.copy == copy }
        }
    }

    /// Clears every copy not yet expired, as `expire` would: called as the app quits, so nothing
    /// copied for a setup outlives it on a clipboard that keeps what it is given.
    static func expireOutstanding() {
        let all = outstanding
        outstanding = []
        for (board, copy) in all { SetupClipboard(board: board).expire(copy) }
    }
}

/// Clears what a setup copied and has not yet expired; the Mac app calls it as it quits.
@MainActor
public func clearSetupClipboard() {
    SetupClipboard.expireOutstanding()
}

/// The system's clipboard.
@MainActor
final class SystemClipboard: TextClipboard {
    static let shared = SystemClipboard()

    #if canImport(UIKit)
        var changeCount: Int { UIPasteboard.general.changeCount }
        var expiresByItself: Bool { true }

        func setText(_ text: String, expires: Date) {
            UIPasteboard.general.setItems([[UTType.plainText.identifier: text]], options: [.expirationDate: expires])
        }

        func text() -> String? { UIPasteboard.general.string }

        func clearContents() { UIPasteboard.general.items = [] }
    #elseif canImport(AppKit)
        private let pasteboard = NSPasteboard.general

        var changeCount: Int { pasteboard.changeCount }
        var expiresByItself: Bool { false }

        func setText(_ text: String, expires: Date) {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }

        func text() -> String? { pasteboard.string(forType: .string) }

        func clearContents() { pasteboard.clearContents() }
    #else
        var changeCount: Int { 0 }
        var expiresByItself: Bool { true }
        func setText(_ text: String, expires: Date) {}
        func text() -> String? { nil }
        func clearContents() {}
    #endif
}
