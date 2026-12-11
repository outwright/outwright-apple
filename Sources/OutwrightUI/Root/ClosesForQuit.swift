// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Combine
public import Foundation
public import SwiftUI

/// Quit on the Mac closes every sheet, alert and dialog first: an app with one open is not quit. The
/// model's own presentations it clears itself (`AppModel.closeSheetsForQuit`); every other one, in any
/// window, follows `closing` through `closesForQuit`.
public enum QuitSheets {
    static let name = Notification.Name("app.outwright.closesSheetsForQuit")

    /// Every presentation in every window is told to close.
    @MainActor static func close() {
        NotificationCenter.default.post(name: name, object: nil)
    }

    /// Fires once each time Quit closes the sheets.
    public static var closing: NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: name)
    }
}

extension View {
    /// The presentation that `close` ends is ended when the app quits (the Mac's Quit).
    public func closesForQuit(_ close: @escaping @MainActor () -> Void) -> some View {
        onReceive(QuitSheets.closing) { _ in close() }
    }

    /// The presentation shown while `isPresented` is true is ended when the app quits.
    public func closesForQuit(_ isPresented: Binding<Bool>) -> some View {
        closesForQuit { isPresented.wrappedValue = false }
    }

    /// The presentation shown while `item` holds a value is ended when the app quits.
    public func closesForQuit<Item>(_ item: Binding<Item?>) -> some View {
        closesForQuit { item.wrappedValue = nil }
    }

    /// What a screen keeps as it goes (`save`), kept too when the app quits with it still open: a
    /// Mac window, unlike a sheet, stays open at Quit, so it would never go.
    public func keepsOnLeaving(_ save: @escaping @MainActor () -> Void) -> some View {
        onDisappear { save() }.closesForQuit(save)
    }
}
