// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

#if os(iOS)
import UIKit

/// Marks, for the perf runs, each touch as it ends (`PerfMarks.input`): a step's time on screen runs
/// from the owner's touch to its content mark, whatever drove the touch. A recognizer on each window
/// that never recognizes: it sees every touch and lets it pass, holding nothing up.
@MainActor enum PerfInput {
    private static var watched: Set<ObjectIdentifier> = []
    private static var input: (@MainActor () -> Void)?

    /// Watches every window, those shown now and those that come.
    static func start(_ input: @escaping @MainActor () -> Void) {
        guard self.input == nil else { return }
        self.input = input
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.windows.forEach(watch)
        }
        let center = NotificationCenter.default
        center.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            let window = note.object as? UIWindow
            MainActor.assumeIsolated {
                if let window { watch(window) }
            }
        }
    }

    private static func watch(_ window: UIWindow) {
        guard let input, watched.insert(ObjectIdentifier(window)).inserted else { return }
        window.addGestureRecognizer(TouchEnds(input))
    }

    /// Tells each touch's end, and never begins: the touches go on to the views as they would.
    private final class TouchEnds: UIGestureRecognizer, UIGestureRecognizerDelegate {
        private let input: @MainActor () -> Void

        init(_ input: @escaping @MainActor () -> Void) {
            self.input = input
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            input()
            state = .failed
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            state = .failed
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

#elseif os(macOS)
import AppKit

/// Marks, for the perf runs, each click as it ends and each key (`PerfMarks.input`): a step's time on
/// screen runs from the owner's input to its content mark. The events go on as they would.
@MainActor enum PerfInput {
    private static var monitor: Any?

    static func start(_ input: @escaping @MainActor () -> Void) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .keyDown]) { event in
            MainActor.assumeIsolated { input() }
            return event
        }
    }
}
#endif
