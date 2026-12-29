// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// A part's name and icon, the same in the phone's list and the Mac window's sidebar: the help and the
/// site say where a setting is by these names.
extension SettingsPart {
    /// Devices is named for the vault where a module keeps the setup in step (`keeps`), and stays
    /// Devices in the open build, whose part only backs up and moves.
    func title(keeps: Bool) -> LocalizedStringKey {
        switch self {
        case .general: "General"
        case .accounts: "Accounts"
        case .devices: keeps ? "Vault & Devices" : "Devices"
        case .commandLine: "Agents & Command Line"
        case .advanced: "Advanced"
        case .help: "Help & Support"
        case .about: "About"
        }
    }

    func icon(keeps: Bool) -> String {
        switch self {
        case .general: Icons.settings
        case .accounts: "at"
        case .devices: keeps ? "lock.shield" : "laptopcomputer.and.iphone"
        case .commandLine: "terminal"
        case .advanced: "gearshape.2"
        case .help: Icons.help
        case .about: "info.circle"
        }
    }
}
