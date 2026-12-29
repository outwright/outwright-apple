// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// What a mail command given on an open conversation leaves the reading screen to do.
enum ConversationStep: Equatable {
    /// Done: nothing more to show.
    case done
    /// A delete in Trash is for good: the owner is asked first.
    case asksDeleteForGood
    /// Move: the folder picker opens.
    case picksFolder
    /// Mark unread: back to the list.
    case backToList
}

extension ThreadModel {
    /// The conversation as the mail commands see it.
    var selection: MailSelection {
        let drafts = app.engineFolders.filter { $0.kind == .drafts }.map(\.id)
        let junk = app.engineFolders.filter { $0.kind == .junk }.map(\.id)
        return MailSelection(
            conversation: items.map(\.row), draftFolders: Set(drafts), junkFolders: Set(junk),
            ownAddresses: ownerAddresses)
    }

    // swiftlint:disable cyclomatic_complexity
    /// A command of the menu bar or the toolbar, given on this conversation: answers open compose
    /// on the message they answer, the changes go to the engine.
    func perform(_ command: MailCommand) -> ConversationStep {
        switch command {
        case .reply, .replyAll, .forward:
            if let kind = MailActions(selection: selection).replyTarget.flatMap(command.answer) { app.compose(kind) }
        case .delete:
            if deleteNeedsConfirmation { return .asksDeleteForGood }
            delete()
        case .archive: archive()
        case .markRead: markRead()
        case .markUnread: return markUnread() == .close ? .backToList : .done
        case .flag: toggleFlag()
        case .move: return .picksFolder
        case .reportJunk, .reportPhishing, .notJunk: command.report.map(report)
        case .blockSender: blockSender()
        }
        return .done
    }
    // swiftlint:enable cyclomatic_complexity
}

/// A message chosen to go to in a conversation; the same message chosen again is another choice.
public struct MessageChoice: Equatable, Sendable {
    public var message: String
    public var number: Int
}

extension ThreadModel {
    /// Goes to one message of the conversation: it is expanded, its body read, and the view scrolls
    /// to it. A message not in the conversation changes nothing.
    public func show(_ message: String) async {
        if !items.contains(where: { $0.id == message }) { await loadRows() }
        guard let index = items.firstIndex(where: { $0.id == message }) else { return }
        items[index].isExpanded = true
        shownMessage = message
        showings &+= 1
        await load(at: index)
    }
}
