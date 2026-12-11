// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import SwiftUI

/// A message being written in a window of its own (the Mac). Closing the window is the phone's
/// sheet going away: the draft is kept, or the inbox says it could not be (`ComposeView`). A window
/// whose request is gone (the app started again) closes.
public struct ComposeWindowView: View {
    let app: AppModel
    let id: UUID
    @Environment(\.dismiss) private var dismiss

    public init(app: AppModel, id: UUID) {
        self.app = app
        self.id = id
    }

    public var body: some View {
        Group {
            if let request = app.composeWindow(id) {
                ComposeSheet(app: app, request: request)
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        .frame(minWidth: 560, idealWidth: 720, minHeight: 420, idealHeight: 640)
        .onDisappear { app.windowClosed(id) }
    }
}

/// A conversation in a window of its own (the Mac, a double-click in the list). A window whose
/// request is gone closes.
public struct MessageWindowView: View {
    let app: AppModel
    let id: UUID
    @Environment(\.dismiss) private var dismiss

    public init(app: AppModel, id: UUID) {
        self.app = app
        self.id = id
    }

    public var body: some View {
        Group {
            if let message = app.messageWindow(id)?.message {
                MessageView(app: app, model: ThreadModel(app: app, message: message), ownWindow: true)
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        .frame(minWidth: 520, idealWidth: 760, minHeight: 420, idealHeight: 720)
        .environment(app)
        .onDisappear { app.windowClosed(id) }
    }
}
