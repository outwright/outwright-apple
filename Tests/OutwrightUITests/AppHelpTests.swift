// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// The help topics every build carries, beside those a module adds.
@MainActor @Suite struct AppHelpTests {
    /// Every topic file in the bundle reads within the Markdown subset, and each topic the app names
    /// is among them with something to show.
    @Test func everyAppTopicIsInTheBundle() throws {
        let topics = try AppHelp.readTopics()
        for topic in AppTopic.allCases {
            let found = HelpTopic.topic(topic.rawValue, in: topics)
            #expect(found != nil, "\(topic.rawValue)")
            #expect(found?.blocks.isEmpty == false, "\(topic.rawValue)")
        }
        #expect(Set(topics.map(\.id)) == Set(AppTopic.allCases.map(\.rawValue)))
    }

    /// A composition that registers them shows Help with them.
    @Test func registeredTopicsShowHelp() {
        var modules = Modules()
        modules.helpTopics += AppHelp.topics()
        #expect(modules.hasHelp)
        for topic in AppTopic.allCases {
            #expect(HelpTopic.topic(topic.rawValue, in: modules.helpTopics) != nil)
        }
    }
}
