// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// What a launch shows: the running version's notes to a new owner, the notes since the last version
/// seen after an update, or nothing.
@Suite struct WhatsNewDecisionTests {
    private func notes(_ text: String = ReleaseNotesTests.fixture) throws -> ReleaseNotes {
        try ReleaseNotes.read(text)
    }

    private func decide(
        _ notes: ReleaseNotes, lastSeen: String?, running: String = "0.2.4", hasAccounts: Bool = true
    ) -> (screen: WhatsNewScreen?, record: Bool) {
        WhatsNewDecision.decide(
            notes: notes,
            WhatsNewSituation(lastSeen: lastSeen, running: running, hasAccounts: hasAccounts))
    }

    private func versions(_ screen: WhatsNewScreen?) -> [String] {
        guard case .notes(let list) = screen else { return [] }
        return list.map(\.name)
    }

    @Test func newDeviceNoAccountWaits() throws {
        let decided = try decide(notes(), lastSeen: nil, hasAccounts: false)
        #expect(decided.screen == nil)
        #expect(!decided.record)
    }

    @Test func newDeviceWithAccountGetsRunningNotes() throws {
        let decided = try decide(notes(), lastSeen: nil)
        #expect(versions(decided.screen) == ["0.2.4"])
        #expect(decided.record)
    }

    @Test func skippedVersions() throws {
        let decided = try decide(notes(), lastSeen: "0.2.1")
        #expect(versions(decided.screen) == ["0.2.4", "0.2.3", "0.2.2"])
        #expect(decided.record)
    }

    @Test func nothingForThisVersionRecordsSilently() throws {
        let decided = try decide(notes(), lastSeen: "0.2.0", running: "0.2.1")
        #expect(decided.screen == nil)
        #expect(decided.record)
    }

    @Test func sameOrOlderShowsNothing() throws {
        for seen in ["0.2.4", "0.2.5"] {
            let decided = try decide(notes(), lastSeen: seen)
            #expect(decided.screen == nil)
            #expect(!decided.record)
        }
    }

    /// A first version of a platform's file without the running version: nothing, and recorded.
    @Test func newDeviceWithoutRunningVersionRecordsSilently() throws {
        let decided = try decide(notes("## Unreleased\n\n- A change.\n"), lastSeen: nil, running: "0.3.0")
        #expect(decided.screen == nil)
        #expect(decided.record)
    }

    /// A local build (`make phone`, `make mac`) shows what is unreleased, then the latest release,
    /// once per build, so the text can be read before it ships.
    @Test func localBuildShowsUnreleasedAndTheLatestReleaseOncePerBuild() throws {
        let first = try decide(notes(), lastSeen: "0.2.4", running: "0.2.4-ba1bd03")
        #expect(versions(first.screen) == ["0.2.4-ba1bd03", "0.2.4"])
        #expect(first.record)
        let again = try decide(notes(), lastSeen: "0.2.4-ba1bd03", running: "0.2.4-ba1bd03")
        #expect(again.screen == nil)
        #expect(!again.record)
        let next = try decide(notes(), lastSeen: "0.2.4-ba1bd03", running: "0.2.4-c0ffee1-dirty")
        #expect(versions(next.screen) == ["0.2.4-c0ffee1-dirty", "0.2.4"])
    }

    @Test func localBuildAfterAnUpdateShowsUnreleasedThenSkippedVersions() throws {
        let decided = try decide(notes(), lastSeen: "0.2.2", running: "0.2.4-ba1bd03")
        #expect(versions(decided.screen) == ["0.2.4-ba1bd03", "0.2.4", "0.2.3"])
    }

    @Test func localBuildWithNothingUnreleasedShowsTheLatestRelease() throws {
        let decided = try decide(notes("## Unreleased\n\n## 0.2.4\n\n- Change.\n"), lastSeen: "0.2.4", running: "0.2.4-ba1bd03")
        #expect(versions(decided.screen) == ["0.2.4"])
        #expect(decided.record)
    }

    /// A release never shows what is unreleased.
    @Test func releaseNeverShowsUnreleased() throws {
        let decided = try decide(notes(), lastSeen: "0.2.3")
        #expect(versions(decided.screen) == ["0.2.4"])
    }
}
