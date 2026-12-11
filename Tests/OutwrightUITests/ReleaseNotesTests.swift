// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// A platform's release notes as the app reads them: each version's text, as it is written.
/// A class whose bundle (the tests') carries no notes.
private final class Marker {}

@Suite struct ReleaseNotesTests {
    static let fixture = """
        # Release notes: iPhone and iPad

        ## Unreleased

        - Not out yet.

        ## 0.2.4 (2026-12-01)

        A note from us.

        - Change.

        ## 0.2.3 (2026-11-21)

        - Older change.

        ## 0.2.2 (2026-11-20)

        Only a message.

        ## 0.2.1 (2026-11-19)

        """

    private func notes() throws -> ReleaseNotes { try ReleaseNotes.read(Self.fixture) }

    private func version(_ text: String) throws -> NotesVersion { try #require(NotesVersion(text)) }

    /// The characters of blocks, one string per block.
    private func text(_ blocks: [HelpBlock]) -> [String] {
        blocks.map { block in
            switch block {
            case .heading(_, let line), .paragraph(let line): String(line.characters)
            case .bullets(let items), .numbered(let items): items.map { String($0.characters) }.joined(separator: "|")
            case .code(let code): code
            }
        }
    }

    /// Everything under a version's heading is shown as it is written, in its order.
    @Test func versionIsShownAsWritten() throws {
        let found = try notes().notes(after: version("0.2.3"), through: version("0.2.4"))
        #expect(found.map(\.version) == [try version("0.2.4")])
        #expect(text(found.first?.blocks ?? []) == ["A note from us.", "Change."])
    }

    /// A heading under a version is part of its text, the sub-headings older notes have included.
    @Test func subheadingsAreText() throws {
        let read = try ReleaseNotes.read(
            "## 0.2.4 (2026-12-01)\n\n- Change.\n\n### Message\n\nHello.\n\n### Message (sv)\n\n### What to Test\n\nTry it.\n")
        let found = read.notes(after: nil, through: try version("0.2.4"))
        #expect(text(found.first?.blocks ?? []) == ["Change.", "Message", "Hello.", "Message (sv)", "What to Test", "Try it."])
    }

    @Test func unreleasedAsALocalBuildShowsIt() throws {
        let found = try #require(try notes().unreleased(build: "0.2.4-ba1bd03"))
        #expect(found.name == "0.2.4-ba1bd03")
        #expect(text(found.blocks) == ["Not out yet."])
        #expect(try notes().unreleased(build: "dev-ba1bd03") == nil)
    }

    @Test func localBuildVersion() throws {
        #expect(try version("0.2.4-3-gabc123") == version("0.2.4"))
        #expect(try version("0.2.10") > version("0.2.9"))
        #expect(NotesVersion("Unreleased") == nil)
        #expect(NotesVersion("") == nil)
    }

    @Test func refusesOutsideSubset() {
        #expect(throws: ReleaseNotesError.self) {
            try ReleaseNotes.read("## 0.2.4 (2026-12-01)\n\n- <img src=x>\n")
        }
        #expect(throws: ReleaseNotesError.self, "the next release's text is checked too") {
            try ReleaseNotes.read("## Unreleased\n\n| a | b |\n")
        }
    }

    /// A version heading the app does not know is a mistake in the file, never passed over in silence.
    @Test func unknownHeadingsAreRefused() {
        for text in [
            "## 0.2.5(2026-12-10)\n\n- A change.\n",
            "## Notes\n\n- A change.\n",
            // The headings of the one file both platforms shared are mistakes now.
            "## Welcome\n\nHello.\n",
        ] {
            #expect(throws: ReleaseNotesError.self, "\(text)") { try ReleaseNotes.read(text) }
        }
    }

    /// A bundle without the notes gives an error, never a crash.
    @Test func missingFromBundle() {
        #expect(throws: ReleaseNotesError.missing) { try ReleaseNotes.bundled(.ios, in: Bundle(for: Marker.self)) }
    }
}
