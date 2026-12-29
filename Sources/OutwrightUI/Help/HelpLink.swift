// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI

/// "Learn more" next to the thing a topic explains: opens the topic in a sheet. It shows only when a
/// module registers a topic with the id, so it never leads nowhere.
public struct HelpLink: View {
    let id: String
    /// The link's text; nil: "Learn more".
    let label: String?
    @Environment(AppModel.self) private var app: AppModel?
    @State private var isOpen = false

    public init(_ id: String, label: String? = nil) {
        self.id = id
        self.label = label
    }

    public var body: some View {
        if let topic = app.flatMap({ HelpTopic.topic(id, in: $0.modules.helpTopics) }) {
            Button { isOpen = true } label: {
                if let label { Text(verbatim: label) } else { Text(ui: "Learn more") }
            }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("help.learnMore.\(id)")
                .closesForQuit($isOpen)
                .sheet(isPresented: $isOpen) {
                    NavigationStack {
                        HelpTopicView(topic: topic)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button { isOpen = false } label: { Text(ui: "Done") }
                                }
                            }
                    }
                    .sheetSize(.card)
                }
        }
    }
}
