// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The pages of the messages and files shown in the locked web view
/// (`ReadingConfiguration.page`), each made once for its content and look, away from the main
/// actor: a web view made anew for the same (scrolled back, opened again) takes the page made.
@MainActor final class ReadingPages {
    /// What a page is made for: the content its HTML came from, and the look.
    struct Key: Hashable, Sendable {
        /// The content the HTML is of; another content is another page.
        let source: UUID
        let allowRemote: Bool
        let dark: Bool
        let adaptsColors: Bool
    }

    /// Makes a page of the HTML: allow remote, dark, adapt colours.
    typealias Build = @Sendable (String, Bool, Bool, Bool) -> String

    static let shared = ReadingPages()

    /// The most pages kept; past it the one asked for longest ago goes.
    static let held = 16

    private let held: Int
    private let build: Build
    private var made: [Key: Task<String, Never>] = [:]
    /// The keys of `made`, the one asked for longest ago first.
    private var order: [Key] = []

    init(held: Int = ReadingPages.held, build: @escaping Build = { html, remote, dark, adapts in
        ReadingConfiguration.page(html: html, allowRemote: remote, dark: dark, adaptsColors: adapts)
    }) {
        self.held = held
        self.build = build
    }

    /// The page of `html` for `key`, made the first time it is asked for.
    func page(_ html: String, key: Key) async -> String {
        if let known = made[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return await known.value
        }
        let build = build
        let task = Task.detached(priority: .userInitiated) {
            build(html, key.allowRemote, key.dark, key.adaptsColors)
        }
        made[key] = task
        order.append(key)
        if order.count > held {
            made[order.removeFirst()] = nil
        }
        return await task.value
    }
}
