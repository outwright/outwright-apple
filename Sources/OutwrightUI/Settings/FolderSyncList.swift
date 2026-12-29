// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
import OutwrightClient

/// An account's folders in the sync settings (L143): how each is synced and whether its new mail
/// alerts as the Inbox's does, the engine's per folder.
@MainActor @Observable
final class FolderSyncModel {
    struct Row: Identifiable, Equatable {
        var folder: MailFolder
        var depth: Int
        var id: String { folder.id }
        /// The Inbox is always kept up to date and always alerts.
        var isFixed: Bool { folder.kind == .inbox }
    }

    private(set) var rows: [Row] = []
    /// The folders whose latest change was not saved.
    private(set) var notSaved: Set<String> = []
    /// The latest alert switched on was one past the most an account may have.
    private(set) var tooManyAlerts = false
    /// Push is on for the account but wakes the phone for the Inbox alone.
    private(set) var pushCoversInboxOnly = false

    @ObservationIgnored private let app: AppModel
    let account: String

    init(app: AppModel, account: String) {
        self.app = app
        self.account = account
    }

    /// Reads the account's folders and whether its push covers them.
    func load() async {
        let account = account
        let folders = await app.onEngine { client throws(ClientError) in try await client.folders(account: account) }
        guard let folders else { return }
        rows = DrawerModel.tree(folders).map { Row(folder: $0.folder, depth: $0.depth) }
        let push = await app.onEngine { client throws(ClientError) in try await client.pushStatus(account: account) }
        let status = push?.account(account)
        pushCoversInboxOnly = status.map { $0.isEnabled && !$0.coversFolders } ?? false
    }

    /// Sets how the folder is synced.
    func set(_ id: String, mode: MailFolderSync) async {
        await change(id) { $0.sync = mode } write: { client throws(ClientError) in
            try await client.setFolderSync(id, mode: mode)
        }
    }

    /// Switches the folder's alerts on or off.
    func set(_ id: String, alerts: Bool) async {
        await change(id) { $0.alerts = alerts } write: { client throws(ClientError) in
            try await client.setFolderSync(id, alerts: alerts)
        }
    }

    /// Shows the change at once and keeps the folder the engine answers; on a refusal the folder is
    /// shown as it was, with why when it was one alert too many.
    private func change(
        _ id: String, _ apply: (inout MailFolder) -> Void,
        write: @Sendable (EngineClient) async throws(ClientError) -> MailFolder
    ) async {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let was = rows[index].folder
        apply(&rows[index].folder)
        let result = await app.onEngineResult(write)
        guard let now = rows.firstIndex(where: { $0.id == id }) else { return }
        switch result {
        case .success(let answered):
            rows[now].folder = answered
            notSaved.remove(id)
            tooManyAlerts = false
        case .failure(let error):
            rows[now].folder = was
            notSaved.insert(id)
            if case .engine(let code, _, _) = error, code == "too_many_alerts" { tooManyAlerts = true }
        }
    }
}
