// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// What the message was when it started or was last kept, so closing asks only after a change. The
/// body is apart (`bodyChanged`): it is not compared on every read.
extension ComposeModel {
    struct Snapshot: Equatable {
        var from: String
        var fromAddress: String
        var to: [MailAddress]
        var cc: [MailAddress]
        var bcc: [MailAddress]
        var subject: String
        var files: [String]
        var ownerLock: Bool?
        var ownerSign: Bool?
    }

    var current: Snapshot {
        Snapshot(
            from: from, fromAddress: fromAddress, to: to, cc: cc, bcc: bcc, subject: subject,
            files: attachments.map { "\($0.name):\($0.data.count)" }, ownerLock: ownerLock,
            ownerSign: ownerSign)
    }

    public var hasChanges: Bool { bodyChanged || current != snapshot }
}
