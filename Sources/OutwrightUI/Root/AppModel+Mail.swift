// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import OutwrightClient
import SwiftUI

/// What a mail list shows: one folder, or every account's Inbox (by the engine's ids).
public enum MailScope: Hashable, Sendable {
    case allAccounts
    case folder(String)

    /// The folder, nil for every account's Inbox.
    public var folder: String? {
        if case .folder(let id) = self { return id }
        return nil
    }
}

/// A list that follows the engine's mail and folder broadcasts.
@MainActor protocol MailListener: AnyObject {
    /// Messages arrived, changed or went in a folder.
    func mailChanged(_ change: MailBroadcast)
    /// An account's folders arrived, changed or went.
    func foldersChanged(account: String)
    /// The engine started answering (again): what was asked of it before may have failed.
    func engineStarted()
    /// An account's first sync ended: mail already there when a folder was first looked at is not
    /// announced as a change, so what was listed meanwhile may be missing it.
    func firstSyncEnded(account: String)
    /// Broadcasts were lost (the app fell behind them): what was kept may be out of step.
    func broadcastsLost()
    /// The engine's work changed (its activity broadcast).
    func activityChanged()
}

extension MailListener {
    func activityChanged() {}
    func engineStarted() {}
    func firstSyncEnded(account: String) {}
    func broadcastsLost() {}
}

struct WeakMailListener {
    weak var listener: (any MailListener)?
}

/// Mail as the lists need it from the engine: the folders, the broadcasts handed to each list,
/// the changes the undo window commits; and from the engine's sync states, whether an account is
/// still getting its mail for the first time.
extension AppModel {
    /// The folder in view, when it is one folder.
    public var folderInView: MailFolder? {
        guard case .folder(let id) = scope else { return nil }
        return engineFolders.first { $0.id == id }
    }

    /// The engine's account whose folder is in view; nil for every account's Inbox.
    public var engineAccountInView: EngineAccount? {
        guard let folder = folderInView else { return nil }
        return engineAccounts.first { $0.id == folder.account }
    }

    /// The account's sync has not ended once since the engine started: an empty list is mail on
    /// its way.
    public func isFirstSync(_ account: String) -> Bool {
        engineAccounts.contains { $0.id == account } && !syncedOnce.contains(account)
    }

    /// `listener` is told every mail and folder broadcast from now on, while it lasts.
    func listenToMail(_ listener: some MailListener) {
        mailListeners.removeAll { $0.listener == nil }
        mailListeners.append(WeakMailListener(listener: listener))
    }

    /// Reads every account's folders from the engine again.
    public func reloadEngineFolders() async {
        guard let folders = await readFolders() else { return }
        engineFolders = folders
        await reloadFolderChanges()
        // An upgrade's favourite folders, once their account's folders are here.
        await handover.applyCarry()
    }

    /// A mail or folder broadcast: the folders' counts follow it, and each list is told.
    func mailBroadcast(_ event: EngineEvent) {
        mailListeners.removeAll { $0.listener == nil }
        switch event.type {
        case "mail":
            guard let change = event.payload?.decode(MailBroadcast.self) else { return }
            if let unread = change.unread { reloads.toldUnread(max(0, unread), folder: change.folder) }
            if let unread = change.unread, let index = engineFolders.firstIndex(where: { $0.id == change.folder }) {
                engineFolders[index].unread = max(0, unread)
            }
            for entry in mailListeners { entry.listener?.mailChanged(change) }
            countBadge()
            // New mail in an Inbox (or a folder not read yet) may be mail to announce.
            let kind = engineFolders.first { $0.id == change.folder }?.kind
            if !change.added.isEmpty, kind == nil || kind == .inbox {
                announceNewMail()
            }
        case "folders":
            guard let account = event.payload?["account"]?.string else { return }
            Task {
                await reloadEngineFolders()
                for entry in mailListeners { entry.listener?.foldersChanged(account: account) }
            }
        default:
            return
        }
    }

    /// An account was turned off here or on again: every list, the calendar, the cards and the
    /// contacts read again what they show, which now leaves it out or holds it again.
    func accountShownChanged() {
        mailListeners.removeAll { $0.listener == nil }
        for entry in mailListeners { entry.listener?.broadcastsLost() }
        calendarChanges &+= 1
        cardsChanged(.all)
        contactsChanged([])
    }

    /// Broadcasts were lost: every list reads again what it shows, the calendar and the cards too,
    /// and what needs the owner's attention is looked at again.
    func broadcastsLost() {
        mailListeners.removeAll { $0.listener == nil }
        for entry in mailListeners { entry.listener?.broadcastsLost() }
        calendarChanges &+= 1
        blockedSendersChanges &+= 1
        cardsChanged(.all)
        Task { await reloadEngineAccounts() }
        lookAgainAtAttention()
        push.pushBroadcastsLost()
    }

    /// Hands the undo window's changes to the engine, as suspended as it may be about to be: the
    /// suspension's grace lets them end. The messages the engine changed, or found gone already
    /// (`not_found`); nil when it could not take the changes.
    func commitMail(_ changes: [MailChange]) async -> Set<String>? {
        guard engineStatus == .ready else { return nil }
        let client = client
        var taken: Set<String> = []
        do throws(ClientError) {
            for change in changes {
                for outcome in try await client.change(change) where outcome.isOK || outcome.code == "not_found" {
                    taken.insert(outcome.id)
                }
            }
            return taken
        } catch {
            if error == .closed { engineLost(client) }
            return taken.isEmpty ? nil : taken
        }
    }

    /// Makes a top-level folder in the account for mail to be moved into (the move picker's New
    /// folder): its engine id, or the problem to show. Nil while a folder change of the account
    /// waits for the server: none is offered then.
    func newFolder(account: String) -> ((String) async -> MailFolderOutcome)? {
        guard !isFolderChangeWaiting(account) else { return nil }
        let edits = folderEdits
        return { name in await edits.create(named: name, in: nil, account: account) }
    }

    /// Runs `body` on the engine and keeps its error, which a screen shows.
    func onEngineResult<Answer: Sendable>(
        _ body: @Sendable (EngineClient) async throws(ClientError) -> Answer
    ) async -> Result<Answer, ClientError> {
        guard await engineThere() else { return .failure(Self.cancelledCall) }
        let client = client
        do throws(ClientError) {
            return .success(try await body(client))
        } catch {
            if error == .closed { engineLost(client) }
            return .failure(error)
        }
    }

    /// What a call ends with when its task is cancelled before the engine answers, as the engine's own
    /// cancel.
    static let cancelledCall = ClientError.engine(code: "cancelled", message: "", payload: nil)

    /// A folder change's refusal in the owner's words; never the engine's text.
    static func folderProblem(_ error: ClientError) -> String {
        guard case .engine(let code, _, _) = error else { return L10n.string("The folder couldn't be changed.") }
        switch code {
        case "invalid_name": return L10n.string("A folder's name can't be empty or contain that character.")
        case "special_folder": return L10n.string("This folder can't be changed.")
        case "folder_change_waiting": return L10n.string("Your last folder change is still on its way to the server.")
        default: return L10n.string("The folder couldn't be changed.")
        }
    }
}

/// How making a folder went: done (with the engine's folder), or a problem to show.
public enum MailFolderOutcome: Equatable, Sendable {
    case done(String)
    case problem(String)
}
