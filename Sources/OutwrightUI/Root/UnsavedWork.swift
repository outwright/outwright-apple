// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// An editor that holds work the owner has not saved (a contact, an event): what the Mac's Quit asks
/// about, Save, Don't Save or Cancel, as Mac apps do.
@MainActor
protocol UnsavedWork: AnyObject {
    /// Something changed since the editor opened, from comparing what it holds with what it opened.
    var hasChanges: Bool { get }
    /// Saves through the editor's own save path; whether it was saved.
    func saveForQuit() async -> Bool
}

/// The owner's answer to Quit over unsaved work.
public enum UnsavedChoice: Sendable, Equatable {
    case save, discard, cancel
}

/// One open editor, held weakly: a closed one goes with its view.
struct OpenEditor {
    weak var editor: (any UnsavedWork)?
}

extension AppModel {
    /// An editor opened: Quit asks about it while it holds changes.
    func editorOpened(_ editor: any UnsavedWork) {
        openEditors.removeAll { $0.editor == nil || $0.editor === editor }
        openEditors.append(OpenEditor(editor: editor))
    }

    /// An editor closed: nothing of it is asked about any more.
    func editorClosed(_ editor: any UnsavedWork) {
        openEditors.removeAll { $0.editor == nil || $0.editor === editor }
    }

    /// The open editors holding unsaved changes, in the order they opened.
    var unsavedEditors: [any UnsavedWork] {
        openEditors.compactMap(\.editor).filter(\.hasChanges)
    }

    /// How many open editors hold unsaved changes (the Mac's Quit asks when any do).
    public var unsavedEditorCount: Int { unsavedEditors.count }

    /// The owner's answer to Quit over unsaved work: whether the quit goes on. Cancel stays, and so
    /// does a Save that fails (the editor stays open with its work); Don't Save goes on, saving nothing.
    public func resolveUnsaved(_ choice: UnsavedChoice) async -> Bool {
        switch choice {
        case .discard:
            return true
        case .cancel:
            quitAbandoned()
            return false
        case .save:
            for editor in unsavedEditors {
                guard await editor.saveForQuit() else {
                    quitAbandoned()
                    return false
                }
            }
            return true
        }
    }

    /// A save made as a screen closes (the settings'), waited for before the app quits.
    func keepUntilQuit(_ save: Task<Void, Never>) {
        closingSaves.append(save)
        let count = closingSaves.count
        // Only the latest few are kept: older ones have long finished.
        if count > 32 { closingSaves.removeFirst(count - 32) }
    }
}
