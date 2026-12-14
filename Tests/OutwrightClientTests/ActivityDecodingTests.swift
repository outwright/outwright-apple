// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

/// The engine's work per account (protocol.md's activity) and when an account last synced, as the
/// app reads them.
@Suite struct ActivityDecodingTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    @Test func decodesActivity() throws {
        let activity = try decode(AccountActivity.self, """
            { "account": "a1", "work": [
              { "kind": "fetch_ahead", "folder": "f7", "done": 340, "total": 3258, "per_minute": 410 },
              { "kind": "search", "waiting": "server" }
            ] }
            """)
        #expect(activity.account == "a1")
        #expect(activity.work == [
            EngineWork(kind: .fetchAhead, folder: "f7", done: 340, total: 3258, perMinute: 410),
            EngineWork(kind: .search, waiting: .server)
        ])
    }

    /// Work in a part of the account rather than a folder says which part; one a newer engine tells
    /// is kept.
    @Test func decodesTheArea() throws {
        let activity = try decode(AccountActivity.self, """
            { "account": "a1", "work": [
              { "kind": "sync", "area": "folders" }, { "kind": "sync", "area": "calendar" },
              { "kind": "sync", "area": "contacts" }, { "kind": "sync", "area": "protocol" },
              { "kind": "sync", "area": "garden" }, { "kind": "sync", "folder": "f2" }
            ] }
            """)
        let areas = activity.work.map(\.area)
        #expect(areas == [.folders, .calendar, .contacts, .mailProtocol, .other("garden"), nil])
    }

    /// The sync an open started says so; any other piece is not opened.
    @Test func decodesOpened() throws {
        let activity = try decode(AccountActivity.self, """
            { "account": "a1", "work": [ { "kind": "sync", "folder": "f2", "opened": true }, { "kind": "sync", "folder": "f3" } ] }
            """)
        #expect(activity.work.map(\.opened) == [true, false])
    }

    /// Work held for a refused sign-in says so.
    @Test func decodesTheWaitForASignIn() throws {
        let activity = try decode(AccountActivity.self, """
            { "account": "a1", "work": [ { "kind": "watch", "waiting": "sign_in" } ] }
            """)
        #expect(activity.work == [EngineWork(kind: .watch, waiting: .signIn)])
    }

    /// A kind or a wait a newer engine tells is kept, not dropped: the status line still shows the work.
    @Test func unknownKindIsKeptAsOther() throws {
        let activity = try decode(AccountActivity.self, """
            { "account": "a1", "work": [ { "kind": "tidy_up", "waiting": "moon" } ] }
            """)
        #expect(activity.work == [EngineWork(kind: .other("tidy_up"), waiting: .other("moon"))])
    }

    /// Counts that make no sense from a hostile engine are read as none.
    @Test func negativeCountsAreNone() throws {
        let activity = try decode(AccountActivity.self, """
            { "account": "a1", "work": [ { "kind": "sync", "done": -4, "total": -1, "per_minute": -9 } ] }
            """)
        #expect(activity.work == [EngineWork(kind: .sync)])
    }

    @Test func syncedAtDecodes() throws {
        let sync = try decode(AccountSync.self, #"{ "state": "synced", "pending": 0, "synced_at": "2026-12-01T07:14:02Z" }"#)
        #expect(sync.syncedAt == Date(timeIntervalSince1970: 1_796_109_242))
        let before = try decode(AccountSync.self, #"{ "state": "syncing", "pending": 0 }"#)
        #expect(before.syncedAt == nil)
    }
}
