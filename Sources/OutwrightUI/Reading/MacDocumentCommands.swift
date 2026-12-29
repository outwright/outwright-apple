// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import AppKit
public import SwiftUI
import WebKit

/// File › Save (⌘S) and Message › Send (⌘Return) for the message being written in the window in
/// front: Send is on exactly when its Send button is, and neither while a send is under way. Equal
/// while that stays, so a redraw is no change of the menu.
public struct MacComposeCommands: Equatable {
    public let canSend: Bool
    public let canSave: Bool
    let save: @MainActor () -> Void
    let send: @MainActor () -> Void

    @MainActor public func saveDraft() { if canSave { save() } }
    @MainActor public func sendMessage() { if canSend { send() } }

    public static func == (lhs: MacComposeCommands, rhs: MacComposeCommands) -> Bool {
        lhs.canSend == rhs.canSend && lhs.canSave == rhs.canSave
    }
}

/// File › Print (⌘P) for the message in front: equal for the same conversation's view (`owner`),
/// so another conversation in front is a change of the menu's.
public struct MacPrint: Equatable {
    let owner: AnyObject
    let print: @MainActor () -> Void

    @MainActor public func callAsFunction() { print() }

    public static func == (lhs: MacPrint, rhs: MacPrint) -> Bool { lhs.owner === rhs.owner }
}

extension FocusedValues {
    @Entry public var macCompose: MacComposeCommands?
    @Entry public var macPrint: MacPrint?
}

/// A message's body printed as it is shown: its HTML through the locked web view showing it (so
/// nothing of the message is loaded again), its text laid out as plain text.
@MainActor enum MacMessagePrinting {
    /// The web views showing a message's HTML, by the content they show.
    private static let pages = NSMapTable<NSUUID, WKWebView>.strongToWeakObjects()

    static func shows(_ source: UUID, in webView: WKWebView) {
        // A page gone leaves its key behind: those are let go of now and then.
        if pages.count > 64 {
            for case let key as NSUUID in pages.keyEnumerator().allObjects where pages.object(forKey: key) == nil {
                pages.removeObject(forKey: key)
            }
        }
        pages.setObject(webView, forKey: source as NSUUID)
    }

    static func print(_ content: MessageContent) {
        let info = NSPrintInfo.shared
        let operation: NSPrintOperation
        if content.html != nil, let page = pages.object(forKey: content.source as NSUUID) {
            operation = page.printOperation(with: info)
            operation.view?.frame = page.bounds
        } else if let text = content.text {
            let width = info.paperSize.width - info.leftMargin - info.rightMargin
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: max(width, 100), height: 100))
            // On paper: black on white, whatever the screen's appearance.
            view.appearance = NSAppearance(named: .aqua)
            view.textColor = .black
            view.isVerticallyResizable = true
            view.string = text
            view.font = .preferredFont(forTextStyle: .body)
            view.sizeToFit()
            operation = NSPrintOperation(view: view, printInfo: info)
        } else {
            return
        }
        if let window = NSApp.keyWindow {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }
}
#endif
