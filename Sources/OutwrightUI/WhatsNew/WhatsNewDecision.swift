// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// What the What's new window shows: the notes of the versions since the one last seen.
public enum WhatsNewScreen: Equatable, Sendable, Identifiable {
    case notes([VersionNotes])

    public var id: String {
        switch self {
        case .notes(let list): "notes " + list.map(\.name).joined(separator: " ")
        }
    }
}

/// Where a launch stands for What's new.
struct WhatsNewSituation {
    /// The version last shown or passed over on this device, as kept; nil before the first.
    var lastSeen: String?
    /// The running build's version: `0.2.4` for a release, `0.2.4-ba1bd03` for a local build.
    var running: String
    var hasAccounts: Bool
}

/// What a launch shows, from the notes, the version last seen on this device and the running one.
enum WhatsNewDecision {
    /// The screen to show, if any, and whether the running version is now to be kept as seen.
    /// No version seen yet: the running version's notes once there is an account. A local build
    /// shows what is unreleased, then the latest release, once per build.
    static func decide(
        notes: ReleaseNotes, _ situation: WhatsNewSituation
    ) -> (screen: WhatsNewScreen?, record: Bool) {
        guard let running = NotesVersion(situation.running) else { return (nil, false) }
        let local = NotesVersion.isLocalBuild(situation.running)
        let lastSeen = situation.lastSeen.flatMap { NotesVersion($0) }
        if let lastSeen {
            guard local ? situation.lastSeen != situation.running : lastSeen < running else { return (nil, false) }
        } else {
            guard situation.hasAccounts else { return (nil, false) }
        }
        var released = notes.notes(after: lastSeen, through: running)
        if local && released.isEmpty, let latest = notes.latest(through: running) { released = [latest] }
        let list = [local ? notes.unreleased(build: situation.running) : nil].compactMap { $0 } + released
        return (list.isEmpty ? nil : .notes(list), true)
    }

    /// What the Help menu and Settings show again: what is unreleased in a local build, then the
    /// latest release; nil with neither.
    static func current(notes: ReleaseNotes, running: String) -> WhatsNewScreen? {
        guard let version = NotesVersion(running) else { return nil }
        let unreleased = NotesVersion.isLocalBuild(running) ? notes.unreleased(build: running) : nil
        let list = [unreleased, notes.latest(through: version)].compactMap { $0 }
        return list.isEmpty ? nil : .notes(list)
    }
}
