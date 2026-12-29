// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The help topics every build carries, by their ids: the files in `Resources/Help/`.
enum AppTopic: String, CaseIterable {
    case jmap
    case passphrase
    case syncStatus = "sync-status"
    case backupFile = "backup-file"
}

/// The help topics every build carries, which each composition adds to `Modules.helpTopics`
/// beside its modules' own.
public enum AppHelp {
    /// The topic on backup files, which a keeper's Your devices links beside its own.
    public static let backupFileTopic = AppTopic.backupFile.rawValue

    /// The topics; none when a file is unusable (the tests refuse one before it ships).
    public static func topics() -> [HelpTopic] {
        (try? readTopics()) ?? []
    }

    /// The topic files of the bundle; an unusable one is an error.
    static func readTopics() throws(HelpError) -> [HelpTopic] {
        try HelpTopic.all(in: .module, folder: "Help")
    }
}
