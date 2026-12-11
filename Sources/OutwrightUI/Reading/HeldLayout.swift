// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// The Mac's reading pane in one pass: the subject, then (one message open) its header held still,
/// a divider and the body scrolling under them; else the subject over the messages. The held header
/// takes its own height up to half the place (its scroll view scrolls what is past that), the
/// messages the rest. Nothing is measured first and laid out again.
struct HeldLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = ProposedViewSize(width: bounds.width, height: nil)
        // Every part but the last at the height it needs; the last (the messages) takes the rest.
        let needs = subviews.dropLast().map { $0.sizeThatFits(width).height }
        let heights = Self.heights(place: bounds.height, needs: needs, holdsHeader: subviews.count == 4)
        var top = bounds.minY
        for (subview, height) in zip(subviews, heights) {
            subview.place(
                at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: height))
            top += height
        }
    }

    /// Each part's height in a place `place` high, from what the parts but the last need: a held
    /// header (the second of them, `holdsHeader`) at most half the place; the last part the rest,
    /// never less than none.
    static func heights(place: CGFloat, needs: [CGFloat], holdsHeader: Bool) -> [CGFloat] {
        var heights = needs.map { $0.isFinite ? max($0, 0) : 0 }
        if holdsHeader, heights.indices.contains(1) {
            heights[1] = min(heights[1], max(place, 0) / 2)
        }
        let used = heights.reduce(0, +)
        return heights + [max(place - used, 0)]
    }
}
