// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Synchronization
import Testing

@testable import OutwrightUI

/// The small helpers around the compose sheet: where its toolbar goes and when its fields fold,
/// the folded line, whether the camera is offered, and the selection the editing script reports,
/// read into what the formatting bar shows (the page holds hostile content, so every value is checked).
@MainActor @Suite struct ComposeLayoutScenarioTests {
    private static func selection(_ fields: [String: Any]) -> EditorSelection? {
        guard case .selected(let selection)? = EditorMessage(fields.merging(["kind": "selection"]) { $1 }) else {
            return nil
        }
        return selection
    }

    @Test(.scenario) func theSheetsLayoutAndWhatTheEditorReports() async throws {
        try await step("on a phone on its side the toolbar goes into the header, otherwise it stays over the keyboard") {
            #expect(ComposeLayout.of(height: .compact) == .toolbarInHeader)
            #expect(ComposeLayout.of(height: .regular) == .toolbarBelow)
            #expect(ComposeLayout.of(height: nil) == .toolbarBelow)
        }
        try await step("on its side the fields fold exactly while the text has the keyboard, unless tapped open") {
            #expect(ComposeLayout.foldsFields(height: .compact, writing: true, unfolded: false))
            #expect(!ComposeLayout.foldsFields(height: .compact, writing: false, unfolded: false))
            #expect(!ComposeLayout.foldsFields(height: .compact, writing: true, unfolded: true))
            #expect(!ComposeLayout.foldsFields(height: .regular, writing: true, unfolded: false))
            #expect(!ComposeLayout.foldsFields(height: nil, writing: true, unfolded: false))
        }
        try await step("the folded line names the recipients, a nameless one by its address") {
            let line = FoldedFields.names([
                MailAddress(name: "Bo", email: "bo@example.org"), MailAddress(name: "", email: "cia@example.org"),
            ])
            #expect(line == "Bo, cia@example.org")
        }
        try await step("the camera is asked of the system once, off the main actor, never as the toolbar is drawn") {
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
            let none = CameraPresence { false }
            await none.check()
            #expect(!none.isAvailable)
        }
        try await step("the selection the script reports is read into the bar: each declared form, and an unknown value is the default") {
            let selection = try #require(Self.selection([
                "strike": true, "block": "h2", "font": "\"Trebuchet MS\", Helvetica", "size": "x-large",
                "colour": "rgb(192, 0, 0)", "align": "center", "indented": true
            ]))
            #expect(selection.strikethrough && selection.indented)
            #expect(selection.style == .heading2 && selection.font == .trebuchet && selection.size == .large)
            #expect(selection.colour == .red && selection.alignment == .centre)
            #expect(Self.selection(["block": "div"])?.style == .normal)
            #expect(Self.selection(["font": "'Times New Roman', Times, serif"])?.font == .timesNewRoman)
            #expect(Self.selection(["size": "xx-large"])?.size == .huge)
            #expect(Self.selection(["colour": "#1F5FBF"])?.colour == .blue)
            #expect(Self.selection(["colour": "rgb(112,48,160)"])?.colour == .purple)
            #expect(Self.selection(["align": "start"])?.alignment == .left)
            let hostile = try #require(Self.selection([
                "block": "script", "font": "expression(alert(1))", "size": "999px", "colour": "rgb(1,2", "align": 42,
                "strike": "yes", "indented": "true"
            ]))
            #expect(hostile.style == nil && hostile.font == nil && hostile.size == .normal && hostile.colour == nil)
            #expect(hostile.alignment == .left && !hostile.strikethrough && !hostile.indented)
            #expect(Self.selection(["font": String(repeating: "Georgia,", count: 1250)])?.font == nil)
            #expect(Self.selection(["colour": "rgb(192, 0, 0)" + String(repeating: " ", count: 300)])?.colour == nil)
            let empty = try #require(Self.selection([:]))
            #expect(empty.style == .normal && empty.font == nil && empty.size == .normal && empty.colour == nil)
        }
        try await step("the sizes step in order, and Normal shows at the owner's text size") {
            #expect(TextSize.small.bigger == .normal && TextSize.normal.bigger == .large && TextSize.large.bigger == .huge)
            #expect(TextSize.huge.bigger == nil && TextSize.huge.smaller == .large && TextSize.small.smaller == nil)
            #expect(EditorPage.zoom(bodySize: 17) * 16 == 17 && EditorPage.zoom(bodySize: 28) * 16 == 28)
            #expect(EditorPage.zoom(bodySize: 0) == 1 && EditorPage.zoom(bodySize: .nan) == 1)
        }
    }
}
