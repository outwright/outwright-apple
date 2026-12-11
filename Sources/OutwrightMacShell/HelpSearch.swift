// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import AppKit
public import OutwrightUI
public import SwiftUI

/// The help window: the topics, opened by the Help menu. Not listed among the window commands, so a
/// build with no topics shows nothing of it.
public struct MacHelpWindow: Scene {
    let app: AppModel?

    public init(app: AppModel?) {
        self.app = app
    }

    public var body: some Scene {
        Window(Text(mac: "Outwright Help"), id: MacHelp.windowID) {
            if let app {
                HelpWindowView(app: app)
            }
        }
        .commandsRemoved()
    }
}

/// The window of what a module adds to Help (`HelpItem`), opened from the Help menu by the item's id.
public struct MacHelpItemWindow: Scene {
    public static let id = "help-item"
    let app: AppModel?

    public init(app: AppModel?) {
        self.app = app
    }

    public var body: some Scene {
        WindowGroup(id: Self.id, for: String.self) { $itemID in
            if let app, let itemID, let item = app.modules.helpItem(id: itemID) {
                HelpItemWindowView(app: app, item: item)
            }
        }
        .commandsRemoved()
    }
}

/// A help item's screen, titled with the item, closed by its own close.
private struct HelpItemWindowView: View {
    let app: AppModel
    let item: any HelpItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        item.content(app: app) { dismiss() }
            .navigationTitle(item.title)
    }
}

/// The scene id of the help window.
public enum MacHelp {
    public static let windowID = "help"
}

/// The Help menu's search field, answered with the help topics: what it finds is a topic's id, and
/// choosing one opens that topic in the help window.
public final class HelpSearch: NSObject, NSUserInterfaceItemSearching, @unchecked Sendable {
    private let topics: [HelpTopic]
    private let open: @MainActor (String) -> Void
    /// The most results the menu shows.
    private static let limit = 20

    public init(topics: [HelpTopic], open: @escaping @MainActor (String) -> Void) {
        self.topics = topics
        self.open = open
    }

    /// The ids of the topics whose title or text holds the query's words; none for an empty query.
    func matches(_ query: String) -> [String] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return HelpTopic.matching(query, in: topics).prefix(Self.limit).map(\.id)
    }

    /// The topic chosen: opened in the help window.
    @MainActor func choose(_ id: String) {
        guard topics.contains(where: { $0.id == id }) else { return }
        open(id)
    }

    public func searchForItems(
        withSearch searchString: String, resultLimit: Int, matchedItemHandler handleMatchedItems: ([Any]) -> Void
    ) {
        handleMatchedItems(Array(matches(searchString).prefix(max(0, resultLimit))))
    }

    public func localizedTitles(forItem item: Any) -> [String] {
        guard let id = item as? String, let topic = HelpTopic.topic(id, in: topics) else { return [] }
        return [topic.title]
    }

    public func performAction(forItem item: Any) {
        guard let id = item as? String else { return }
        Task { @MainActor in choose(id) }
    }
}

/// Registers the topics with the Help menu's search field, and opens the help window for a chosen
/// one. Does nothing while no module registers a topic.
public struct HelpMenuSearch: ViewModifier {
    let app: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var search: HelpSearch?

    public init(app: AppModel) {
        self.app = app
    }

    public func body(content: Content) -> some View {
        content.task {
            guard app.modules.hasHelp, search == nil else { return }
            let handler = HelpSearch(topics: app.modules.helpTopics) { id in
                app.helpTopic = id
                openWindow(id: MacHelp.windowID)
            }
            search = handler
            NSApplication.shared.registerUserInterfaceItemSearchHandler(handler)
        }
    }
}
