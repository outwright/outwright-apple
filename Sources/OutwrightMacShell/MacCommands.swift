// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import AppKit
import Foundation
public import OutwrightUI
public import SwiftUI

/// The menu bar: New Message in File, Search Mail in Edit, a Message menu acting on the conversation
/// in front (`MailActions` decides what is enabled), a Format menu acting on the message being
/// written, and a Quit that works whatever is open.
/// The shortcuts are Outlook for Mac's where it has one, else the Mac's own.
public struct MacCommands: Commands {
    let app: AppModel?
    let updates: MacUpdates?

    public init(app: AppModel?, updates: MacUpdates? = nil) {
        self.app = app
        self.updates = updates
    }

    /// The menus read nothing that changes here: each item that changes (the Message menu's with the
    /// conversation in front, Check for Updates with an update under way) is a view that reads its own,
    /// so a change redraws that item and never the whole menu bar.
    public var body: some Commands {
        CommandGroup(replacing: .newItem) { NewMessageItem(app: app) }
        CommandGroup(replacing: .saveItem) { SaveItem() }
        CommandGroup(replacing: .printItem) { PrintItem() }
        // Show Sidebar (⌃⌘S), as every Mac app with a sidebar has it.
        SidebarCommands()
        CommandGroup(before: .sidebar) {
            // The sections, as Outlook for Mac numbers them.
            Button { app?.selectedTab = .mail } label: { Text(mac: "Mail") }.keyboardShortcut("1")
            Button { app?.selectedTab = .calendar } label: { Text(mac: "Calendar") }.keyboardShortcut("2")
            Button { app?.selectedTab = .contacts } label: { Text(mac: "Contacts") }.keyboardShortcut("3")
            Divider()
        }
        CommandGroup(after: .textEditing) { SearchItem() }
        CommandMenu(Text(mac: "Message")) { MessageMenuItems() }
        CommandMenu(Text(mac: "Format")) { ComposeFormatMenu() }
        // Replaces the Help item SwiftUI adds, which looks for an Apple Help Book; shown only while
        // some module registers a topic. What's new shows the latest notes again, while there are any.
        CommandGroup(replacing: .help) { HelpMenuItems(app: app) }
        // Check for Updates under About, as Mac apps have it.
        CommandGroup(after: .appInfo) { CheckForUpdatesItem(updates: updates) }
        CommandGroup(replacing: .appTermination) {
            // Above Quit, where someone leaving looks.
            UninstallItem(updates: updates)
            Divider()
            Button { MacAppDelegate.quit() } label: { Text(mac: "Quit Outwright") }
                .keyboardShortcut("q")
        }
    }
}

/// File › New Message, opened here, not only by a window's opener: there may be no window left.
private struct NewMessageItem: View {
    let app: AppModel?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            guard let app else { return }
            MacMenu.newMessage(app) { openWindow(id: $0, value: $1) }
        } label: {
            Text(mac: "New Message")
        }
            .keyboardShortcut("n")
            .disabled(app == nil)
    }
}

/// Edit › Search: the window's search field, as Find is in every Mac app; Outlook for Mac has it on ⌘F too.
private struct SearchItem: View {
    @FocusedValue(\.macFind) private var find

    var body: some View {
        Button { find?() } label: { Text(mac: "Search") }
            .keyboardShortcut("f")
            .disabled(find == nil)
    }
}

/// File › Save: the message being written, kept in Drafts.
private struct SaveItem: View {
    @FocusedValue(\.macCompose) private var compose

    var body: some View {
        Button { compose?.saveDraft() } label: { Text(mac: "Save") }
            .keyboardShortcut("s")
            .disabled(compose?.canSave != true)
    }
}

/// File › Print…: the message in front.
private struct PrintItem: View {
    @FocusedValue(\.macPrint) private var print

    var body: some View {
        Button { print?() } label: { Text(mac: "Print…") }
            .keyboardShortcut("p")
            .disabled(print == nil)
    }
}

/// Message › Send: the message being written, while its Send button is on.
private struct SendItem: View {
    @FocusedValue(\.macCompose) private var compose

    var body: some View {
        Button { compose?.sendMessage() } label: { Text(mac: "Send") }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(compose?.canSend != true)
    }
}

/// The Message menu, acting on the conversation in front (`MailActions` decides what is enabled).
private struct MessageMenuItems: View {
    @FocusedValue(\.mailCommands) private var mail
    @FocusedValue(\.macListKeys) private var listKeys

    var body: some View {
        command("Reply", .reply).keyboardShortcut("r")
        command("Reply All", .replyAll).keyboardShortcut("r", modifiers: [.command, .shift])
        command("Forward", .forward).keyboardShortcut("j")
        SendItem()
        Divider()
        command("Archive", .archive).keyboardShortcut("a", modifiers: [.command, .control])
        // With Command: a plain Delete key in the menu would take Backspace from every text field;
        // ⌘⌫ pressed while typing is the text's.
        Button {
            MacMenu.delete(mail, event: NSApp.currentEvent, responder: NSApp.keyWindow?.firstResponder)
        } label: {
            Text(mac: "Delete")
        }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(!MacMenu.isEnabled(.delete, in: mail))
        Divider()
        command("Mark as Read", .markRead).keyboardShortcut("t")
        command("Mark as Unread", .markUnread).keyboardShortcut("t", modifiers: [.command, .shift])
        command(mail?.actions.isFlagged == true ? "Unflag" : "Flag", .flag)
            .keyboardShortcut("l", modifiers: [.command, .shift])
        command("Move to Folder…", .move).keyboardShortcut("m", modifiers: [.command, .shift])
        Menu {
            command("Junk", .reportJunk)
            command("Phishing", .reportPhishing)
        } label: {
            Text(mac: "Report Junk")
        }
        .disabled(!MacMenu.isEnabled(.reportJunk, in: mail))
        command("Block Sender", .blockSender)
        command("Not Junk", .notJunk)
        Divider()
        // Outlook for Mac's next and previous item.
        Button { listKeys?(.next) } label: { Text(mac: "Next Message") }
            .keyboardShortcut("]", modifiers: .control)
            .disabled(listKeys == nil)
        Button { listKeys?(.previous) } label: { Text(mac: "Previous Message") }
            .keyboardShortcut("[", modifiers: .control)
            .disabled(listKeys == nil)
    }

    private func command(_ title: LocalizedStringKey, _ command: MailCommand) -> some View {
        Button { mail?(command) } label: { Text(mac: title) }
            .disabled(!MacMenu.isEnabled(command, in: mail))
    }
}

/// Help › Outwright Help, while some module registers a topic.
private struct HelpMenuItems: View {
    let app: AppModel?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if app?.usage.hasWhatsNew == true {
            Button {
                // On the main window, which may have been closed.
                openWindow(id: "main")
                app?.usage.showWhatsNew()
            } label: { Text(mac: "What's New in Outwright") }
            .disabled(app?.usage.canShowWhatsNewAgain != true)
        }
        if app?.modules.hasHelp == true {
            Button { openWindow(id: MacHelp.windowID) } label: { Text(mac: "Outwright Help") }
        }
        // What the modules add to Help, each in a window of its own.
        ForEach(app?.modules.shownHelpItems ?? [], id: \.id) { item in
            Button { openWindow(id: MacHelpItemWindow.id, value: item.id) } label: { Text(item.title) }
        }
    }
}

/// Check for Updates…, not while an update or uninstall is under way.
private struct CheckForUpdatesItem: View {
    let updates: MacUpdates?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            openWindow(id: MacUpdateWindow.id)
            Task { await updates?.check() }
        } label: {
            Text(mac: "Check for Updates…")
        }
        .disabled(updates?.canCheck != true || updates?.isWorking == true)
    }
}

/// Uninstall Outwright…, not while an update or uninstall is under way.
private struct UninstallItem: View {
    let updates: MacUpdates?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            updates?.askToUninstall()
            openWindow(id: MacUpdateWindow.id)
        } label: {
            Text(mac: "Uninstall Outwright…")
        }
        .disabled(updates == nil || updates?.isWorking == true)
    }
}

/// What the menu bar's items do, apart from the menus that show them.
@MainActor
enum MacMenu {
    /// New Message: a message to write, its window opened here, since there may be no window left
    /// to open it.
    static func newMessage(_ app: AppModel, opening: (_ scene: String, _ value: UUID) -> Void) {
        app.compose(.new)
        MacWindowOpener.open(app, opening: opening)
    }

    /// A mailto link another app opened: a message to write from it, its window opened here, as New
    /// Message's.
    static func mailto(_ link: String, _ app: AppModel, opening: (_ scene: String, _ value: UUID) -> Void) {
        app.compose(.mailto(link))
        MacWindowOpener.open(app, opening: opening)
    }

    /// Delete: the conversation in front's, unless the key that chose it (`event`) goes to the text
    /// being typed (`responder`, a text view or a field of a message's page).
    static func delete(_ mail: MailCommandTarget?, event: NSEvent?, responder: NSResponder?) {
        MacMenuKeys.route(event, responder: responder) { mail?(.delete) }
    }

    /// Whether a Message menu item is enabled: only for a conversation in front that allows it.
    static func isEnabled(_ command: MailCommand, in mail: MailCommandTarget?) -> Bool {
        mail?.allows(command) == true
    }
}
