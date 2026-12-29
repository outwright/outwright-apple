// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// What Settings is drawn on.
public enum SettingsPlatform: Sendable {
    case phone, mac
}

/// Which parts Settings has and which module sections stand in each: written once, drawn by the
/// phone's list and the Mac window's sidebar (a row per part, opening its page). The command line's part
/// is the Mac's, and only when a module puts a section in it; Advanced is there only when it has rows
/// (`advanced`): an account's advanced setting. Help is the phone's, when there is any (`help`): the Mac
/// has its Help menu.
public struct SettingsLayout {
    private let placed: [SettingsPart: [Int]]
    private let platform: SettingsPlatform
    private let advanced: Bool
    private let help: Bool

    @MainActor public init(
        sections: [any SettingsSection], platform: SettingsPlatform, advanced: Bool = false, help: Bool = false
    ) {
        var placed: [SettingsPart: [Int]] = [:]
        for (index, section) in sections.enumerated() { placed[section.settingsPart, default: []].append(index) }
        self.placed = placed
        self.platform = platform
        self.advanced = advanced
        self.help = help
    }

    public var parts: [SettingsPart] {
        SettingsPart.allCases.filter { part in
            switch part {
            case .commandLine: platform == .mac && placed[part]?.isEmpty == false
            case .advanced: advanced
            case .help: platform == .phone && help
            default: true
            }
        }
    }

    /// The indexes of the sections that stand in `part`, in their order.
    public func sections(in part: SettingsPart) -> [Int] { placed[part] ?? [] }
}

/// A page open over the phone's Settings list: a part's, or an account's.
enum SettingsPage: Hashable {
    case part(SettingsPart)
    case account(String)
}

/// The pages open over the phone's Settings list.
enum SettingsPath {
    /// Where Settings opens: the list, or an account's page, whose back goes to Accounts.
    static func opening(account: String?) -> [SettingsPage] {
        account.map { [.part(.accounts), .account($0)] } ?? []
    }

    /// The pages still to show: one of an account that is gone closes, a part's stays.
    static func keeping(_ path: [SettingsPage], held: [String]) -> [SettingsPage] {
        path.filter { page in
            if case .account(let id) = page { held.contains(id) } else { true }
        }
    }
}
