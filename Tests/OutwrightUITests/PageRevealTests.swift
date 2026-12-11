// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// A message's page is shown in one step once it is whole, never drawn in as it loads, and never
/// left hidden: a failed load or a page that never says it is whole is shown anyway. Out of view it
/// keeps its height, and the same web view back in view shows at once.
@MainActor @Suite struct PageRevealTests {
    private let patience = Duration.seconds(3)

    private func reveal(_ sleeps: ManualSleeps) -> PageReveal {
        PageReveal(patience: patience, sleep: sleeps.sleep)
    }

    private func waiting(_ reveal: PageReveal, _ key: String) -> Task<Void, Never> {
        Task { await reveal.wait(for: key) }
    }

    @Test func aPageIsShownOnlyOnceWhole() {
        let reveal = PageReveal()
        reveal.made("m1", view: 1)
        #expect(!reveal.isShown("m1"))
        #expect(reveal.isFirstLoad("m1"))
        reveal.whole("m1", view: 1)
        #expect(reveal.isShown("m1"))
        #expect(!reveal.isFirstLoad("m1"))
    }

    @Test func anotherPageStartsHiddenAgain() {
        let reveal = PageReveal()
        reveal.made("k1", view: 1)
        reveal.whole("k1", view: 1)
        reveal.made("k2", view: 2)
        reveal.left("k1")
        #expect(!reveal.isShown("k2"))
        #expect(reveal.isFirstLoad("k2"))
        reveal.whole("k2", view: 2)
        #expect(reveal.isShown("k2"))
        #expect(!reveal.isShown("k1"))
    }

    @Test func aPageThatNeverSaysItIsWholeIsShownAfterThePatience() async throws {
        let sleeps = ManualSleeps()
        let reveal = reveal(sleeps)
        reveal.made("m1", view: 1)
        let waits = waiting(reveal, "m1")
        try await waitUntil { sleeps.count(patience) == 1 }
        sleeps.end(patience)
        await waits.value
        #expect(reveal.isShown("m1"))
    }

    /// The patience of a page left behind does not show the one after it.
    @Test func anEarlierPagesPatienceShowsNothingOfTheNext() async throws {
        let sleeps = ManualSleeps()
        let reveal = reveal(sleeps)
        reveal.made("m1", view: 1)
        let first = waiting(reveal, "m1")
        try await waitUntil { sleeps.count(patience) == 1 }
        reveal.made("m2", view: 2)
        let second = waiting(reveal, "m2")
        try await waitUntil { sleeps.count(patience) == 2 }
        sleeps.endOldest(patience)
        await first.value
        #expect(!reveal.isShown("m2"))
        #expect(!reveal.isShown("m1"))
        second.cancel()
    }

    @Test func aPageThatCannotLoadIsNotLeftHidden() {
        let reveal = PageReveal()
        reveal.made("m1", view: 1)
        reveal.gaveUp("m1")
        #expect(reveal.isShown("m1"))
    }

    /// The message folded and opened again: its page is hidden from the moment it went, keeps its
    /// height, and the new web view shows once it is whole, with no spinner meanwhile.
    @Test func aPageOpenedAgainIsHiddenUntilWhole() {
        let reveal = PageReveal()
        reveal.made("m1", view: 1)
        reveal.appeared("m1")
        reveal.whole("m1", view: 1)
        reveal.left("m1")
        #expect(!reveal.isShown("m1"))
        reveal.made("m1", view: 2)
        reveal.appeared("m1")
        #expect(!reveal.isShown("m1"))
        #expect(!reveal.isFirstLoad("m1"), "its height is known: no placeholder, no spinner")
        reveal.whole("m1", view: 2)
        #expect(reveal.isShown("m1"))
    }

    /// Something pushed over the reader, or a row scrolled out of sight and back, the same web view
    /// kept: hidden without losing its height, and shown again at once, with no spinner.
    @Test func aPageCoveredAndUncoveredShowsAgainAtOnce() {
        let reveal = PageReveal()
        reveal.made("m1", view: 1)
        reveal.appeared("m1")
        reveal.whole("m1", view: 1)
        reveal.left("m1")
        #expect(!reveal.isFirstLoad("m1"))
        reveal.appeared("m1")
        #expect(reveal.isShown("m1"))
    }

    /// The patience started again as the page comes back changes nothing of a page shown again.
    @Test func thePatienceStartedOnUncoverKeepsThePageShown() async throws {
        let sleeps = ManualSleeps()
        let reveal = reveal(sleeps)
        reveal.made("m1", view: 1)
        reveal.whole("m1", view: 1)
        reveal.left("m1")
        reveal.appeared("m1")
        let waits = waiting(reveal, "m1")
        try await waitUntil { sleeps.count(patience) == 1 }
        sleeps.end(patience)
        await waits.value
        #expect(reveal.isShown("m1"))
    }

    /// A fast page whole before its view has appeared: shown, and its return to view without being
    /// left changes nothing.
    @Test func aPageWholeBeforeItAppearedStaysShown() {
        let reveal = PageReveal()
        reveal.made("m1", view: 1)
        reveal.whole("m1", view: 1)
        reveal.appeared("m1")
        #expect(reveal.isShown("m1"))
        // Left and back with a new web view that was never whole: it waits.
        reveal.left("m1")
        reveal.made("m1", view: 2)
        reveal.appeared("m1")
        #expect(!reveal.isShown("m1"))
    }

    /// A page left before it was whole is not shown on its return without a new load.
    @Test func aPageLeftBeforeItWasWholeStaysHidden() {
        let reveal = PageReveal()
        reveal.made("m1", view: 1)
        reveal.appeared("m1")
        reveal.left("m1")
        reveal.appeared("m1")
        #expect(!reveal.isShown("m1"))
        #expect(reveal.isFirstLoad("m1"))
    }

    /// A new web view made for the page while it is still shown (no leave before it): hidden.
    @Test func aWebViewMadeWhileThePageIsShownHidesIt() async throws {
        let reveal = PageReveal()
        reveal.made("m1", view: 1)
        reveal.whole("m1", view: 1)
        reveal.made("m1", view: 2)
        try await waitUntil { !reveal.isShown("m1") }
        #expect(!reveal.isShown("m1"))
        reveal.whole("m1", view: 2)
        #expect(reveal.isShown("m1"))
    }

    /// A key change makes the new page's web view before the old page is left: the new one, once
    /// whole and covered, still shows again at once when uncovered.
    @Test func aKeyChangeKeepsTheNewPagesOwnWebView() {
        let reveal = PageReveal()
        reveal.made("k1", view: 1)
        reveal.whole("k1", view: 1)
        reveal.made("k2", view: 2)
        reveal.left("k1")
        reveal.whole("k2", view: 2)
        reveal.left("k2")
        reveal.appeared("k2")
        #expect(reveal.isShown("k2"))
        // Back to the first key: a new web view, which waits until it is whole.
        reveal.made("k1", view: 3)
        reveal.left("k2")
        reveal.appeared("k1")
        #expect(!reveal.isShown("k1"))
    }

    /// A late word from a web view no longer in use (K1, K2, K1 again) shows nothing.
    @Test func aWholeFromAnEarlierWebViewIsIgnored() {
        let reveal = PageReveal()
        reveal.made("k1", view: 1)
        reveal.made("k2", view: 2)
        reveal.left("k1")
        reveal.made("k1", view: 3)
        reveal.left("k2")
        reveal.whole("k1", view: 1)
        #expect(!reveal.isShown("k1"))
        reveal.whole("k1", view: 3)
        #expect(reveal.isShown("k1"))
    }
}
