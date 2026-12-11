// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Synchronization
import Testing

@testable import OutwrightUI

/// Whether compose offers the camera: asked of the system once, off the main actor, never as the
/// toolbar is drawn.
@MainActor @Suite struct CameraPresenceTests {
    @Test func theCameraIsAskedForOnceHoweverOftenItIsRead() async {
        let asked = Mutex(0)
        let presence = CameraPresence {
            asked.withLock { $0 += 1 }
            return true
        }
        #expect(!presence.isAvailable, "not offered before the system has answered")
        await presence.check()
        for _ in 0..<10 { #expect(presence.isAvailable) }
        await presence.check()
        #expect(asked.withLock { $0 } == 1)
    }

    @Test func noCameraIsNotOffered() async {
        let presence = CameraPresence { false }
        await presence.check()
        #expect(!presence.isAvailable)
    }
}
