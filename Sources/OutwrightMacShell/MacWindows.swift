// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import OutwrightUI
public import SwiftUI

/// The Mac's windows beside the main one: a message being written, and a conversation, each in a
/// window of its own, opened by its request's id (`AppModel.composeWindows`, `messageWindows`).
/// Neither is restored at the next start: its request lives only as long as the app.
public struct MacWindows: Scene {
    let app: AppModel?

    public init(app: AppModel?) {
        self.app = app
    }

    public var body: some Scene {
        WindowGroup(Text(mac: "New Message"), id: MacWindowID.compose, for: ComposeRequest.ID.self) { $id in
            if let app, let id {
                ComposeWindowView(app: app, id: id)
                    .sheetRoom()
                    .modifier(MacWindowOpener(app: app))
                    .modifier(OwnerConfirmOpener(confirms: app.ownerConfirms))
            }
        }
        .defaultSize(width: 720, height: 640)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        WindowGroup(Text(mac: "Message"), id: MacWindowID.message, for: MessageRequest.ID.self) { $id in
            if let app, let id {
                MessageWindowView(app: app, id: id)
                    .sheetRoom()
                    .modifier(MacWindowOpener(app: app))
                    .modifier(OwnerConfirmOpener(confirms: app.ownerConfirms))
            }
        }
        .defaultSize(width: 760, height: 720)
        .restorationBehavior(.disabled)
        .commandsRemoved()
    }
}

/// The scenes' identifiers.
enum MacWindowID {
    static let main = "main"
    static let compose = "compose"
    static let message = "message"
}

/// Opens the windows the model asks for (`AppModel.windowsToOpen`, and the main window by
/// `AppModel.mainWindowRequests`), each once. Every window of the
/// app carries it, and New Message opens its own, so a request opens at once whichever windows are
/// left.
public struct MacWindowOpener: ViewModifier {
    let app: AppModel
    @Environment(\.openWindow) private var openWindow

    public init(app: AppModel) {
        self.app = app
    }

    public func body(content: Content) -> some View {
        content
            .onChange(of: app.composeWindows.map(\.id), initial: true) { _, _ in
                MacWindowOpener.open(app, with: openWindow)
            }
            .onAppear { MacAppDelegate.openWindow = openWindow }
            .onChange(of: app.messageWindows.map(\.id), initial: true) { _, _ in
                MacWindowOpener.open(app, with: openWindow)
            }
            // A sheet of the main window's asked for from another: the main window opens, or comes to
            // the front, so the sheet shows there.
            .onChange(of: app.mainWindowRequests) { _, _ in openWindow(id: MacWindowID.main) }
    }

    /// Opens every window the model has not had opened yet.
    @MainActor
    static func open(_ app: AppModel, with openWindow: OpenWindowAction) {
        open(app) { openWindow(id: $0, value: $1) }
    }

    /// Opens every window the model has not had opened yet, each by its scene and value.
    @MainActor
    static func open(_ app: AppModel, opening: (_ scene: String, _ value: UUID) -> Void) {
        for window in scenes(app.windowsToOpen()) {
            opening(window.scene, window.value)
        }
    }

    /// The scene each window opens in, and the value it opens with.
    nonisolated static func scenes(_ windows: [AppWindow]) -> [(scene: String, value: UUID)] {
        windows.map { window in
            switch window {
            case .compose(let id): (MacWindowID.compose, id)
            case .message(let id): (MacWindowID.message, id)
            }
        }
    }
}
