// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI

/// How much room a sheet asks for on the Mac, where it is a window's sheet and would otherwise be
/// as small as its content allows: forms clip their labels then.
public enum SheetSize: Sendable {
    /// A form: Add account, Settings, an editor, a setup.
    case form
    /// A card or a page to read: a person, an event, help.
    case card

    var minimum: CGSize {
        switch self {
        case .form: CGSize(width: 520, height: 520)
        case .card: CGSize(width: 440, height: 420)
        }
    }

    var ideal: CGSize {
        switch self {
        case .form: CGSize(width: 600, height: 680)
        case .card: CGSize(width: 520, height: 600)
        }
    }

    /// The minimum and ideal size in a window whose content is `room` high (nil when unknown): no
    /// taller than fits in it, so a sheet never hangs out below a small window such as Settings,
    /// and its form scrolls instead.
    func fitted(in room: CGFloat?) -> (minimum: CGSize, ideal: CGSize) {
        guard let room, room.isFinite else { return (minimum, ideal) }
        // A sheet drops from the top of the window's content: it keeps a margin above the bottom.
        let fits = max(room - Self.margin, 0)
        return (
            CGSize(width: minimum.width, height: min(minimum.height, fits)),
            CGSize(width: ideal.width, height: min(ideal.height, fits)))
    }

    /// The room a sheet leaves below it in its window.
    static let margin: CGFloat = 24
}

extension EnvironmentValues {
    /// The height of the window's content a sheet opened in it has room for; nil outside a window
    /// that measures it (`sheetRoom()`).
    @Entry var sheetRoom: CGFloat?
}

/// Measures the window's content for the sheets opened in it (`SheetSize.fitted`). Only the
/// sheets read it, so a resize draws nothing else again.
struct SheetRoom: ViewModifier {
    @State private var height: CGFloat?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { height = $0 })
            .environment(\.sheetRoom, height)
    }
}

/// A sheet's size on the Mac, fitted to the window it opens in.
private struct SheetSizing: ViewModifier {
    let size: SheetSize
    @Environment(\.sheetRoom) private var room

    func body(content: Content) -> some View {
        let fitted = size.fitted(in: room)
        content
            .frame(
                minWidth: fitted.minimum.width, idealWidth: fitted.ideal.width, maxWidth: .infinity,
                minHeight: fitted.minimum.height, idealHeight: fitted.ideal.height, maxHeight: .infinity)
            .formStyle(.grouped)
    }
}

extension View {
    /// On the Mac, the sheet's minimum and ideal size, fitted to its window (`sheetRoom()`), and its
    /// forms grouped as on the phone, the labels over the fields' width rather than in a column of
    /// their own. Nothing elsewhere.
    public func sheetSize(_ size: SheetSize) -> some View {
        #if os(macOS)
        modifier(SheetSizing(size: size))
        #else
        self
        #endif
    }

    /// On a Mac window's content: the room its sheets have (`SheetSize.fitted`).
    public func sheetRoom() -> some View {
        modifier(SheetRoom())
    }
}
