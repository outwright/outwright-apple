// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Synchronization
import Testing

@testable import OutwrightMacShell

/// What the ask did, in order.
private final class Steps: Sendable {
    let list = Mutex<[String]>([])
    func add(_ step: String) { list.withLock { $0.append(step) } }
    var all: [String] { list.withLock { $0 } }
}

/// The Mac asks to notify through the daemon's bundle, which macOS shows the prompt for only when
/// LaunchServices starts it: once, only while the daemon's notices are not allowed yet.
@Suite struct MacNotificationAskTests {
    @Test func alreadyAllowedAsksNothing() async {
        let steps = Steps()
        let ask = MacNotificationAsk(
            allowed: { steps.add("status"); return true }, prompt: { steps.add("prompt"); return true },
            replan: { steps.add("replan") })
        #expect(await ask.ask())
        #expect(steps.all == ["status"])
    }

    @Test func notYetAllowedPromptsThenReadsTheAnswer() async {
        let steps = Steps()
        let answers = Mutex([false, true])
        let ask = MacNotificationAsk(
            allowed: { steps.add("status"); return answers.withLock { $0.removeFirst() } },
            prompt: { steps.add("prompt"); return true }, replan: { steps.add("replan") })
        #expect(await ask.ask())
        // Allowed now: the reminders refused before are handed over again.
        #expect(steps.all == ["status", "prompt", "status", "replan"])
    }

    @Test func aRefusalIsSaid() async {
        let steps = Steps()
        let ask = MacNotificationAsk(
            allowed: { steps.add("status"); return false }, prompt: { steps.add("prompt"); return true },
            replan: { steps.add("replan") })
        #expect(await !ask.ask())
        #expect(steps.all == ["status", "prompt", "status"])
    }

    @Test func aPromptThatCouldNotBeShownIsARefusal() async {
        let steps = Steps()
        let ask = MacNotificationAsk(
            allowed: { steps.add("status"); return false }, prompt: { steps.add("prompt"); return false },
            replan: { steps.add("replan") })
        #expect(await !ask.ask())
        #expect(steps.all == ["status", "prompt"])
    }
}
