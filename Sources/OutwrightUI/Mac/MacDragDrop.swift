// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
public import CoreTransferable
import Foundation
public import OutwrightClient
import UniformTypeIdentifiers

extension UTType {
    /// Messages dragged within Outwright: their engine ids, nothing of what they say.
    static let outwrightMessages = UTType(exportedAs: "app.outwright.messages", conformingTo: .data)
}

/// Messages dragged from the Mac's list: their account, their engine ids and the folder each is in.
/// Only ids: nothing of a message's content leaves the app through a drag, and only Outwright reads
/// its type.
public struct MessageDrag: Codable, Equatable, Sendable, Transferable {
    public let account: String
    public let ids: [String]
    /// Each message's folder, by the engine's id, in the order of `ids`.
    public let folders: [String]

    public init(account: String, ids: [String], folders: [String]) {
        self.account = account
        self.ids = ids
        self.folders = folders
    }

    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .outwrightMessages)
    }
}

/// What a drop of messages onto a folder does.
public enum MacDropEffect: Equatable, Sendable {
    case refuse
    /// Move these messages (the engine's move, through the undo window) to the folder.
    case move([String], to: String)
}

/// Drops in the Mac window: messages onto a folder of the sidebar, files onto a message being written.
public enum MacDrop {
    /// Messages move to a folder of their own account; those already in it stay where they are, so
    /// nothing moves twice, and a drop where all of them are already is refused.
    public static func decide(_ drag: MessageDrag, onto folder: MailFolder) -> MacDropEffect {
        guard drag.account == folder.account, !drag.ids.isEmpty, drag.ids.count == drag.folders.count else {
            return .refuse
        }
        let moving = zip(drag.ids, drag.folders).filter { $0.1 != folder.id }.map(\.0)
        return moving.isEmpty ? .refuse : .move(moving, to: folder.id)
    }

    /// The files of a drop that compose takes, and how many it refuses (`ComposeModel.droppable`).
    static func files(_ urls: [URL]) -> (accepted: [URL], refused: Int) {
        ComposeModel.droppable(urls)
    }

    /// Attaches the files dropped on a message being written (`ComposeModel.attachDropped`).
    @MainActor static func attach(_ urls: [URL], to model: ComposeModel) async -> ComposeModel.AttachFailures {
        await model.attachDropped(urls)
    }
}

extension MacMailCommands {
    /// What a drag of `ids` carries: every row chosen when the dragged row is one of them, else the
    /// dragged rows; nil when they are not of one account (each account moves within its own folders).
    func drag(_ ids: Set<String>) -> MessageDrag? {
        let dragged = ids.isSubset(of: selection.rows) ? selection.rows : ids
        let rows = selection.listed.filter { dragged.contains($0.id) }
        guard let account = rows.first?.account, rows.allSatisfy({ $0.account == account }) else { return nil }
        return MessageDrag(account: account, ids: rows.map(\.id), folders: rows.map(\.folder))
    }

    /// Moves the dragged messages to the folder, as Move does: one batch, so one Undo. False when
    /// the drop is refused.
    @discardableResult
    func drop(_ drag: MessageDrag, onto folder: MailFolder) -> Bool {
        guard case .move(let ids, let target) = MacDrop.decide(drag, onto: folder) else { return false }
        inbox.move(Set(ids), to: target)
        return true
    }
}
#endif
