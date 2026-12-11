// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// A view's model is made once, when it is first drawn, not each time a redraw makes the view again.
@MainActor @Suite struct MadeOnceTests {
    private final class Thing {}

    @Test func madeOnceHowEverOftenAsked() {
        var made = 0
        let once = MadeOnce<Thing>()
        let first = once { made += 1; return Thing() }
        for _ in 0..<10 {
            #expect(once { made += 1; return Thing() } === first)
        }
        #expect(made == 1)
    }

    /// A redraw makes the message view again with the conversation's model as its argument: none is
    /// made until the view is drawn.
    @Test func makingTheMessageViewMakesNoModel() async throws {
        let world = try await MailWorld.make()
        var made = 0
        func model() -> ThreadModel {
            made += 1
            return ThreadModel(app: world.app, message: "m1")
        }
        for _ in 0..<10 {
            _ = MessageView(app: world.app, model: model(), inMacPane: true)
        }
        #expect(made == 0)
    }
}
