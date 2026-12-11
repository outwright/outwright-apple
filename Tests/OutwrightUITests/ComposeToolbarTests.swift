// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// The formatting bar over the web editor: it shows the selection's formatting and applies its
/// buttons to the editor.
@MainActor @Suite struct ComposeToolbarTests {
    @Test func theBarShowsTheSelectionsFormatting() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.editorSelected(EditorSelection(bold: true, list: .bullet))
        #expect(model.selection.bold)
        #expect(ComposeToolbar.isOn(.bold, in: model.selection))
        #expect(!ComposeToolbar.isOn(.italic, in: model.selection))
        #expect(ComposeToolbar.isOn(.bulletList, in: model.selection))
        #expect(!ComposeToolbar.isOn(.numberedList, in: model.selection))
        #expect(!ComposeToolbar.isOn(.link(nil), in: model.selection))
    }

    @Test func aFormatButtonAppliesToTheEditor() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        let editor = FakeComposeEditor()
        model.attachEditor(editor)
        model.format(.bold)
        model.format(.bulletList)
        model.editorSelected(EditorSelection(hasRange: true))
        #expect(model.addLink("example.org/a", text: "ignored"))
        model.editorSelected(EditorSelection())
        #expect(model.addLink("mailto:bo@example.org", text: " Bo "))
        #expect(model.addLink("example.org", text: ""))
        #expect(!model.addLink("javascript:alert(1)", text: ""))
        #expect(editor.applied == [
            .bold, .bulletList, .link(URL(string: "https://example.org/a")),
            .link(URL(string: "mailto:bo@example.org"), text: "Bo"),
            .link(URL(string: "https://example.org"), text: "example.org")
        ])
    }

    /// Compose opens writing in the body: the focus asked for before the editor is there is given
    /// once it is.
    @Test func theBodyTakesTheFocusOnceTheEditorIsThere() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.focusBody()
        let editor = FakeComposeEditor()
        model.attachEditor(editor)
        #expect(editor.focused == 1)
        model.focusBody()
        #expect(editor.focused == 2)
    }
}
