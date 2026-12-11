// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// Compose and messages in windows of their own, where the platform has windows (the Mac): the
/// model keeps each window's request by its id; the window opens by the id and asks for the request,
/// and a window whose request is gone closes.
extension AppModel {
    /// A message open in compose is never swapped away: another waits until it is closed. Where
    /// there are windows (the Mac), each opens in a window of its own at once.
    public func compose(_ kind: ComposeRequest.Kind) {
        let request = ComposeRequest(kind: kind)
        if capabilities.windows {
            composeWindows.append(request)
        } else if composeRequest != nil {
            pendingCompose = request
        } else {
            composeRequest = request
        }
    }

    /// The message being written in the window with this id; nil once it is gone.
    public func composeWindow(_ id: UUID) -> ComposeRequest? {
        composeWindows.first { $0.id == id }
    }

    /// The message shown in the window with this id; nil once it is gone.
    public func messageWindow(_ id: UUID) -> MessageRequest? {
        messageWindows.first { $0.id == id }
    }

    /// A message (a double-click in the list) opens in a window of its own, where there are windows.
    public func openMessageWindow(_ message: String) {
        guard capabilities.windows else { return }
        messageWindows.append(MessageRequest(message: message, account: nil))
    }

    /// The windows asked for and not yet opened, in the order asked, each handed out once: every
    /// window of the app asks, and New Message in the menu bar, so one opens with the main window closed.
    public func windowsToOpen() -> [AppWindow] {
        let all = composeWindows.map { AppWindow.compose($0.id) } + messageWindows.map { AppWindow.message($0.id) }
        let new = all.filter { !openedWindows.contains($0.id) }
        openedWindows.formUnion(new.map(\.id))
        return new
    }

    /// The window with this id closed: its request is gone.
    public func windowClosed(_ id: UUID) {
        openedWindows.remove(id)
        composeWindows.removeAll { $0.id == id }
        messageWindows.removeAll { $0.id == id }
    }
}

/// A window of its own to open: a message being written, or a conversation, by its request's id.
public enum AppWindow: Sendable, Equatable {
    case compose(UUID)
    case message(UUID)

    public var id: UUID {
        switch self {
        case .compose(let id), .message(let id): id
        }
    }
}
