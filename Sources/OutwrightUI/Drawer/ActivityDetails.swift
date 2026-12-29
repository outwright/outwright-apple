// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import SwiftUI

/// What the engine is doing, opened from the status line: for each account it works for, a row
/// per piece of work (what it is, its folder, how far it has got, its rate, what it waits for) and
/// when the account was last checked. A sheet on the phone, a popover on the Mac.
struct ActivityDetails: View {
    @Bindable var app: AppModel
    /// Shown as a sheet, with its own bar and Done; a popover has neither.
    var asSheet = true
    @Environment(\.dismiss) private var dismiss

    /// The accounts with work now, in the accounts' order.
    private var busy: [(account: EngineAccount, work: [EngineWork])] {
        app.engineAccounts.compactMap { account in
            let work = app.engineActivity[account.id]?.work ?? []
            return work.isEmpty ? nil : (account, work)
        }
    }

    var body: some View {
        if asSheet {
            NavigationStack {
                content
                    .navigationTitle(Text(ui: "What Outwright is doing"))
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button { dismiss() } label: { Text(ui: "Done") }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        } else {
            content.frame(minWidth: 300, idealWidth: 340, minHeight: 160, idealHeight: 280)
        }
    }

    private var content: some View {
        List {
            if busy.isEmpty {
                Text(ui: "Nothing running now").foregroundStyle(.secondary)
            }
            ForEach(busy, id: \.account.id) { account, work in
                Section {
                    ForEach(Array(work.enumerated()), id: \.offset) { _, piece in
                        row(piece)
                    }
                } header: {
                    Text(verbatim: account.name.isEmpty ? account.address : account.name)
                } footer: {
                    if let syncedAt = account.sync.syncedAt {
                        Text(ui: "Last checked \(Self.when(syncedAt))")
                    }
                }
            }
        }
        .accessibilityIdentifier("activity.details")
    }

    private func row(_ work: EngineWork) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: Self.what(work))
            let facts = facts(work)
            if !facts.isEmpty {
                Text(verbatim: facts.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
            }
            if let waiting = work.shownWait {
                Label { Text(verbatim: Self.why(waiting)) } icon: { Image(systemName: Icons.workWaits) }
                    .font(.footnote).foregroundStyle(Theme.warning)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The folder, how far, and how fast, as far as each is known.
    private func facts(_ work: EngineWork) -> [String] {
        var out: [String] = []
        if let folder = work.folder, let found = app.engineFolders.first(where: { $0.id == folder }) {
            out.append(FolderNames.name(found))
        }
        if work.total > 0 {
            out.append(String(format: L10n.string("%@ of %@"), work.done.formatted(), work.total.formatted()))
        } else if work.done > 0 {
            out.append(work.done.formatted())
        }
        if work.perMinute > 0 {
            out.append(String(format: L10n.string("%@ a minute"), work.perMinute.formatted()))
        }
        return out
    }

    /// What the piece is: a sync says what it brings in step when that is not a folder's mail.
    static func what(_ work: EngineWork) -> String {
        switch work.kind {
        case .sync: syncing(work.area)
        case .fetchAhead: L10n.string("Downloading messages ahead")
        case .search: L10n.string("Searching the server")
        case .queue: L10n.string("Sending your changes")
        case .watch: L10n.string("Watching for new mail")
        case .other: L10n.string("Working")
        }
    }

    /// A sync, by the part of the account it brings in step; a folder's (or one an older engine
    /// doesn't name) is plainly syncing, its folder beneath.
    static func syncing(_ area: EngineWorkArea?) -> String {
        switch area {
        case .folders: L10n.string("Updating the folder list")
        case .calendar: L10n.string("Syncing calendars")
        case .contacts: L10n.string("Syncing contacts")
        case .mailProtocol: L10n.string("Switching between IMAP and JMAP")
        case .other, nil: L10n.string("Syncing")
        }
    }

    nonisolated static func why(_ wait: EngineWait) -> String {
        switch wait {
        case .server: L10n.string("Waiting for the server")
        // Never shown: a wait for a connection is work under way to the owner (`shownWait`).
        case .connection: L10n.string("Working")
        case .backoff: L10n.string("Waiting to try again")
        case .network: L10n.string("Waiting for the network")
        case .setting: L10n.string("Paused by your settings")
        case .signIn: L10n.string("Waiting for you to sign in")
        case .owner: L10n.string("Waiting for you to check the account")
        case .other: L10n.string("Waiting")
        }
    }

    /// The time alone today, else the day and the time.
    static func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(date: .abbreviated, time: .shortened)
    }
}
