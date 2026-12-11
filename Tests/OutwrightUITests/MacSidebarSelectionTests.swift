// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The Mac sidebar's highlighted row, set by a click: All inboxes, a folder, or the same folder
/// among the favourites.
@MainActor @Suite struct MacSidebarSelectionTests {
    @Test func aClickedRowIsWhatTheMailShows() async throws {
        var (inbox, receipts) = ("", "")
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            receipts = await mail.addFolder(anna, "Receipts")
            inbox = await mail.folder(anna, .inbox)
        }
        let app = world.app
        app.capabilities = .mac
        let drawer = DrawerModel(app: app, selected: nil)
        let navigation = MacNavigation(
            app: app, drawer: drawer, calendar: CalendarModel(app: app), contacts: ContactsModel(app: app))
        await drawer.setFavorites([receipts])
        try await waitUntil { navigation.favorites.map(\.id) == [receipts] }
        #expect(navigation.favorites.map(\.id) == [receipts])

        navigation.sidebarSelection = .favorite(receipts)
        #expect(app.scope == .folder(receipts))
        #expect(navigation.sidebarSelection == .favorite(receipts))

        navigation.sidebarSelection = .folder(receipts)
        #expect(navigation.sidebarSelection == .folder(receipts))

        navigation.sidebarSelection = .allInboxes
        #expect(app.scope == .allAccounts)
        #expect(navigation.sidebarSelection == .allInboxes)

        navigation.sidebarSelection = .folder(inbox)
        navigation.sidebarSelection = nil
        #expect(app.scope == .folder(inbox))
    }
}
#endif
