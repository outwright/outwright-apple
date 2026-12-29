// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightUI
import SwiftUI
import UIKit

/// Lays app lock's cover over its window scene in a window of its own, above alerts, so a sheet
/// already open (compose, Settings) is covered too, in the app switcher's picture as well.
struct LockWindowInstaller: UIViewRepresentable {
    let lock: AppLock
    /// The lock's `isCovered`, read in the scene's body so a change reaches `updateUIView`.
    let covered: Bool

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.isUserInteractionEnabled = false
        view.lock = lock
        view.covered = covered
        return view
    }

    func updateUIView(_ view: InstallerView, context: Context) {
        view.covered = covered
    }

    /// Makes the cover's window once it knows its scene, and shows or hides it. While it shows, the
    /// app under it has no keyboard and no key status, so nothing typed (a hardware keyboard's
    /// shortcuts included) reaches the hidden screens and the keyboard never stands over the cover.
    final class InstallerView: UIView {
        var lock: AppLock?
        var covered = false {
            didSet { if covered != oldValue { show() } }
        }
        private var cover: UIWindow?

        private func show() {
            guard let cover else { return }
            if covered {
                window?.endEditing(true)
                cover.isHidden = false
                cover.makeKey()
            } else {
                cover.isHidden = true
                window?.makeKey()
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard cover == nil, let scene = window?.windowScene, let lock else { return }
            let cover = UIWindow(windowScene: scene)
            cover.windowLevel = .alert + 1
            let host = UIHostingController(rootView: LockCoverView(lock: lock))
            host.view.backgroundColor = .clear
            // VoiceOver reads the cover alone, never the mail under it.
            host.view.accessibilityViewIsModal = true
            cover.rootViewController = host
            cover.isHidden = true
            self.cover = cover
            if covered { show() }
        }
    }
}
