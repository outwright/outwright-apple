// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import SwiftUI

/// The Mac window's panes (the list, the reading pane, the calendar, the Today pane, an event's
/// details) are one kind of card, as Outlook's are and as the system's floating sidebar is: rounded,
/// edged with a hairline, a gap around each, all under the toolbar.
enum MacPaneStyle {
    static let corner: CGFloat = 14
    /// The space around a card: between two cards it is twice this.
    static let inset: CGFloat = 4
}

extension View {
    /// This view as one of the window's cards.
    func macPane() -> some View {
        // A list's own background hidden, so every card is the one colour.
        scrollContentBackground(.hidden)
            .background(Theme.background)
            .clipShape(.rect(cornerRadius: MacPaneStyle.corner))
            .overlay {
                RoundedRectangle(cornerRadius: MacPaneStyle.corner).strokeBorder(Theme.separator, lineWidth: 1)
            }
            .padding(MacPaneStyle.inset)
    }

    /// This view as a card whose edge toward the reading pane (`edge`: leading for a pane on the
    /// right, trailing for the list on the left) is dragged to change its width, within `bounds`;
    /// `close` is called when the bounds close it.
    func macPane(
        width: Binding<Double>, bounds: MacPaneBounds, edge: HorizontalEdge = .leading,
        close: @escaping () -> Void = {}
    ) -> some View {
        frame(width: bounds.shown(width.wrappedValue))
            .macPane()
            .overlay(alignment: edge == .leading ? .leading : .trailing) {
                MacPaneEdge(width: width, bounds: bounds, edge: edge, close: close)
            }
    }
}

/// How wide a side pane may be, and whether dragging it narrow closes it.
struct MacPaneBounds: Equatable {
    let narrowest: CGFloat
    let widest: CGFloat
    let standard: CGFloat
    /// How far past the narrowest the edge goes before the pane closes; nil when it never closes.
    let closesPast: CGFloat?

    /// The Today pane closes when dragged well past its narrowest, as Outlook's does.
    static let today = MacPaneBounds(narrowest: 220, widest: 360, standard: 260, closesPast: 60)
    static let event = MacPaneBounds(narrowest: 280, widest: 460, standard: 340, closesPast: nil)
    static let list = MacPaneBounds(narrowest: 280, widest: 560, standard: 360, closesPast: nil)

    /// The pane for an edge dragged `translation` from `start`, positive toward the pane's inside
    /// (rightwards for a pane on the right).
    func dragged(from start: CGFloat, by translation: CGFloat) -> MacPaneDrag {
        let proposed = shown(start) - translation
        guard proposed.isFinite else { return .width(shown(start)) }
        if let closesPast, proposed < narrowest - closesPast { return .close }
        return .width(shown(proposed))
    }

    /// A width (a saved one too) brought within the bounds.
    func shown(_ width: CGFloat) -> CGFloat {
        guard !width.isNaN else { return standard }
        return min(max(width, narrowest), widest)
    }
}

/// What a drag of a side pane's edge comes to.
enum MacPaneDrag: Equatable {
    case width(CGFloat)
    case close
}

/// The drag handle of a side card: the gap before it, with the resize pointer.
private struct MacPaneEdge: View {
    @Binding var width: Double
    let bounds: MacPaneBounds
    let edge: HorizontalEdge
    let close: () -> Void
    /// The width when the drag began, nil while no drag is under way.
    @State private var dragStart: Double?

    var body: some View {
        Color.clear
            .frame(width: MacPaneStyle.inset * 2)
            .offset(x: edge == .leading ? -MacPaneStyle.inset : MacPaneStyle.inset)
            .contentShape(.rect)
            .pointerStyle(.frameResize(position: edge == .leading ? .leading : .trailing))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = dragStart ?? width
                        dragStart = start
                        let inward = edge == .leading ? drag.translation.width : -drag.translation.width
                        switch bounds.dragged(from: start, by: inward) {
                        case .width(let new): width = new
                        case .close:
                            width = start
                            dragStart = nil
                            close()
                        }
                    }
                    .onEnded { _ in dragStart = nil })
            .accessibilityHidden(true)
    }
}
#endif
