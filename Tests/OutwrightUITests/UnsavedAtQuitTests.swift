// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// An editor whose changes and save are scripted.
@MainActor
private final class FakeEditor: UnsavedWork {
    var hasChanges: Bool
    let saves: Bool
    private(set) var saved = 0

    init(hasChanges: Bool, saves: Bool = true) {
        self.hasChanges = hasChanges
        self.saves = saves
    }

    func saveForQuit() async -> Bool {
        saved += 1
        return saves
    }
}

@MainActor @Suite struct UnsavedAtQuitTests {
    @Test func cleanEditorsNeverAsk() {
        let app = AppModel()
        let contact = ContactEditorModel(app: app, editing: nil, prefill: nil)
        let event = EventEditorModel(app: app, editing: nil, day: Date(timeIntervalSince1970: 1_800_000_000))
        app.editorOpened(contact)
        app.editorOpened(event)
        #expect(app.unsavedEditors.isEmpty)
    }

    @Test func aDirtyEditorAsks() {
        let app = AppModel()
        let contact = ContactEditorModel(app: app, editing: nil, prefill: nil)
        let event = EventEditorModel(app: app, editing: nil, day: Date(timeIntervalSince1970: 1_800_000_000))
        app.editorOpened(contact)
        app.editorOpened(event)
        contact.details.note = "typed"
        #expect(app.unsavedEditors.count == 1)
        event.details.title = "Planning"
        #expect(app.unsavedEditors.count == 2)
        // A closed editor is not asked about.
        app.editorClosed(contact)
        #expect(app.unsavedEditors.count == 1)
    }

    @Test func cancelAbortsTheQuitAndClearsQuitting() async {
        let app = AppModel()
        let editor = FakeEditor(hasChanges: true)
        app.editorOpened(editor)
        app.closeSheetsForQuit()
        #expect(await app.resolveUnsaved(.cancel) == false)
        #expect(!app.usage.view.quitting)
        #expect(editor.saved == 0)
    }

    @Test func saveSavesThenQuits() async {
        let app = AppModel()
        let dirty = FakeEditor(hasChanges: true)
        let clean = FakeEditor(hasChanges: false)
        app.editorOpened(dirty)
        app.editorOpened(clean)
        #expect(await app.resolveUnsaved(.save) == true)
        #expect(dirty.saved == 1)
        #expect(clean.saved == 0)
    }

    /// A save that fails keeps the app open on the editor, as a Mac app does.
    @Test func aFailedSaveStays() async {
        let app = AppModel()
        let editor = FakeEditor(hasChanges: true, saves: false)
        app.editorOpened(editor)
        #expect(await app.resolveUnsaved(.save) == false)
        #expect(!app.usage.view.quitting)
        #expect(editor.saved == 1)
    }

    @Test func dontSaveQuitsSavingNothing() async {
        let app = AppModel()
        let editor = FakeEditor(hasChanges: true)
        app.editorOpened(editor)
        #expect(await app.resolveUnsaved(.discard) == true)
        #expect(editor.saved == 0)
    }

    /// What a settings screen saves as it closes reaches the engine before the app quits.
    @Test func settingsSavedOnClosingAreWaitedForAtQuit() async throws {
        let app = AppModel()
        let done = Flag()
        let gate = CommandGate()
        app.keepUntilQuit(Task {
            await gate.wait()
            done.set()
        })
        let quitting = Task { await app.prepareToQuit() }
        // Quit has taken the save to wait for it: only then does the save end.
        try await waitUntil("the quit waiting for the save") { app.closingSaves.isEmpty }
        await gate.release()
        _ = await quitting.value
        #expect(done.isSet)
    }
}

@MainActor
private final class Flag {
    private(set) var isSet = false
    func set() { isSet = true }
}
