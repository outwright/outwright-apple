// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

extension ThreadItemView {
    /// What the web view is made for: another is a new web view, its page loaded again.
    struct WebKey: Hashable {
        let remote: Bool
        let dark: Bool
        let asWritten: Bool

        /// The content's `cid:` pictures are not part of it: those that come later go into the page
        /// shown (`LockedWebView.Coordinator.picturesCame`).
        init(content: MessageContent, remote: Bool, dark: Bool, asWritten: Bool) {
            self.remote = remote
            self.dark = dark
            self.asWritten = asWritten
        }
    }
}
