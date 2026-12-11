// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI

/// One topic, drawn from its blocks. A link opens on a tap only; nothing is fetched to show it.
struct HelpTopicView: View {
    let topic: HelpTopic

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HelpBlocksView(blocks: topic.bodyBlocks)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle(Text(verbatim: topic.title))
        .inlineNavigationTitle()
    }
}

/// Blocks of the help's Markdown subset, one under the other (a help topic, What's new).
struct HelpBlocksView: View {
    let blocks: [HelpBlock]

    var body: some View {
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
            view(for: block)
        }
    }

    @ViewBuilder private func view(for block: HelpBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(text).font(level == 1 ? .title2.bold() : level == 2 ? .headline : .subheadline.bold())
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            Text(text)
        case .bullets(let items):
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "•")
                    Text(item)
                }
            }
        case .numbered(let items):
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "\(index + 1).")
                    Text(item)
                }
            }
        case .code(let code):
            Text(verbatim: code).font(.footnote.monospaced()).textSelection(.enabled)
        }
    }
}

/// Every registered topic, searchable by title and text; a topic opens on a tap.
public struct HelpListView: View {
    let topics: [HelpTopic]
    @State private var query = ""

    public init(topics: [HelpTopic]) {
        self.topics = topics
    }

    public var body: some View {
        List(HelpTopic.matching(query, in: topics)) { topic in
            // A destination, not a value: the settings' stack has a typed path (`[String]`) that
            // takes no `HelpTopic`, so a value link there opened nothing.
            NavigationLink {
                HelpTopicView(topic: topic)
            } label: {
                Text(verbatim: topic.title)
            }
        }
        .searchable(text: $query)
        .navigationTitle(Text(ui: "Help"))
        .inlineNavigationTitle()
        .overlay {
            if HelpTopic.matching(query, in: topics).isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
    }
}

/// The Mac's help window: the topics, and the one the Help menu's search chose (`AppModel.helpTopic`)
/// opened.
public struct HelpWindowView: View {
    let app: AppModel
    @State private var path: [HelpTopic] = []

    public init(app: AppModel) {
        self.app = app
    }

    public var body: some View {
        NavigationStack(path: $path) {
            HelpListView(topics: app.modules.helpTopics)
                .navigationDestination(for: HelpTopic.self) { HelpTopicView(topic: $0) }
        }
        .frame(minWidth: 420, minHeight: 360)
        .onChange(of: app.helpTopic, initial: true) { _, id in
            guard let id, let topic = HelpTopic.topic(id, in: app.modules.helpTopics) else { return }
            path = [topic]
            app.helpTopic = nil
        }
        .environment(app)
    }
}
