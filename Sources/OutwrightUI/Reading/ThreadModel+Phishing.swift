// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

extension ThreadModel {
    /// Not phishing on one marked message: reported as not junk, so the server takes `$Phishing`
    /// away. A message in Junk goes to the Inbox and leaves the view; anywhere else it stays where
    /// it is. Its warning goes at once and comes back with Undo, or when the engine refuses it.
    public func notPhishing(_ id: String) {
        guard let item = items.first(where: { $0.id == id }), item.content?.phishing == true else { return }
        let leavesJunk = app.engineFolders.first { $0.id == item.row.folder }?.kind == .junk
        pending.stage(
            [.report([id], .notJunk)], hiding: leavesJunk ? [id] : [],
            text: leavesJunk ? UndoText.reported(.notJunk)(1) : UndoText.notPhishing,
            restore: { [weak self] ids in
                for id in ids { self?.setPhishing(true, id) }
            },
            putAside: { [weak self] ids in
                for id in ids { self?.setPhishing(false, id) }
            })
    }

    /// What a tapped link in the message asks before it opens: a marked message's says so.
    func linkTarget(_ url: URL, in id: String) -> LinkTarget {
        LinkTarget(url: url, phishing: items.first { $0.id == id }?.content?.phishing == true)
    }

    private func setPhishing(_ marked: Bool, _ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].content?.phishing = marked
    }
}
