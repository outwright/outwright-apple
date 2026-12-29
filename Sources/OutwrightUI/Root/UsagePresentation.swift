// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI

/// A build's optional explanation and controls for usage statistics.
@MainActor public protocol UsagePresentation: SettingsSection {
    var needsConsent: Bool { get }
    func consentPage() -> AnyView
    func declined()
}

extension UsagePresentation {
    /// The statistics stand in About.
    public var settingsPart: SettingsPart { .about }
}
