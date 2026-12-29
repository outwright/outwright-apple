// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import QuartzCore
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The segment running along the work bar while the work goes on: a third of the bar, crossing it
/// every 1.4 s. Core Animation moves it, out of the app's own drawing, so nothing of SwiftUI runs
/// for a frame of it; animated in SwiftUI (a timeline or a repeated animation), every frame laid the
/// sidebar out again, 120 times a second for as long as a sync ran.
struct RunningSegment {
    /// One crossing.
    static let crossing: CFTimeInterval = 1.4
    /// The segment's share of the bar.
    static let share: CGFloat = 0.3

    /// The segment's frame at its start, left of the bar, and the run of its centre across it.
    static func sweep(of segment: CALayer, across bounds: CGRect) {
        let width = bounds.width * share
        segment.frame = CGRect(x: -width, y: 0, width: width, height: bounds.height)
        segment.cornerRadius = bounds.height / 2
        let run = CABasicAnimation(keyPath: "position.x")
        run.fromValue = -width / 2
        run.toValue = bounds.width + width / 2
        run.duration = crossing
        run.repeatCount = .infinity
        run.isRemovedOnCompletion = false
        segment.removeAnimation(forKey: "run")
        segment.add(run, forKey: "run")
    }

    /// Sweeps again when the bounds changed or the run was taken away (the system removes a layer's
    /// animations when the app goes to the background or the view leaves its window), so the
    /// segment never stands still while the work goes on.
    static func keep(_ segment: CALayer, across bounds: CGRect, swept: inout CGRect) {
        guard bounds.width > 0, bounds != swept || segment.animation(forKey: "run") == nil else { return }
        swept = bounds
        sweep(of: segment, across: bounds)
    }
}

#if os(iOS)
extension RunningSegment: UIViewRepresentable {
    func makeUIView(context: Context) -> SweepView { SweepView(frame: .zero) }
    func updateUIView(_ view: SweepView, context: Context) {}
}

/// The view the segment runs in; it takes no touches.
final class SweepView: UIView {
    private let segment = CALayer()
    private var swept: CGRect = .null

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.addSublayer(segment)
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: SweepView, _) in view.paint() }
        NotificationCenter.default.addObserver(
            self, selector: #selector(cameToFront), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        RunningSegment.keep(segment, across: bounds, swept: &swept)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        RunningSegment.keep(segment, across: bounds, swept: &swept)
    }

    /// Back from the background, where the system took the run away.
    @objc private func cameToFront() {
        RunningSegment.keep(segment, across: bounds, swept: &swept)
    }

    private func paint() {
        segment.backgroundColor = UIColor(Theme.accent).resolvedColor(with: traitCollection).cgColor
    }
}
#else
extension RunningSegment: NSViewRepresentable {
    func makeNSView(context: Context) -> SweepView { SweepView(frame: .zero) }
    func updateNSView(_ view: SweepView, context: Context) {}
}

/// The view the segment runs in; it takes no clicks.
final class SweepView: NSView {
    private let segment = CALayer()
    private var swept: CGRect = .null

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(segment)
        paint()
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        RunningSegment.keep(segment, across: bounds, swept: &swept)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        RunningSegment.keep(segment, across: bounds, swept: &swept)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            segment.backgroundColor = NSColor(Theme.accent).cgColor
        }
    }
}
#endif
