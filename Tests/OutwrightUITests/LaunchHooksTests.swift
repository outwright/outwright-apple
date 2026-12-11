// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

@objc(OutwrightTestHooks)
@MainActor
final class TestHooks: NSObject, LaunchHooks {
    var clockOffset: TimeInterval { 90 }
}

/// A sample hook that counts the sample models it makes.
@objc(OutwrightCountingSampleHooks)
@MainActor
final class CountingSampleHooks: NSObject, LaunchHooks {
    static var made = 0

    func sampleModel() -> AppModel? {
        Self.made += 1
        return AppModel()
    }
}

@MainActor
@Suite(.serialized) struct LaunchHooksTests {
    @Test func noHooksMeansTheRealClockAndNoSample() {
        let hooks = LaunchHookSet(named: [])
        #expect(hooks.clockOffset == 0)
        #expect(hooks.sampleModel() == nil)
        #expect(!hooks.startsSample)
    }

    @Test func hooksAreFoundByTheirName() {
        let hooks = LaunchHookSet(named: ["OutwrightTestHooks"])
        #expect(hooks.clockOffset == 90)
    }

    @Test func aNameThatIsNoHookIsIgnored() {
        #expect(LaunchHookSet(named: ["NoSuchClass", "NSObject"]).clockOffset == 0)
    }

    /// Each sample model starts an engine on the sample's one home: a second would open it beside the first.
    @Test func theSampleModelIsMadeOnce() {
        CountingSampleHooks.made = 0
        let model = LaunchHookSet(named: ["OutwrightCountingSampleHooks"]).sampleModel()
        #expect(model != nil)
        #expect(CountingSampleHooks.made == 1)
    }
}
