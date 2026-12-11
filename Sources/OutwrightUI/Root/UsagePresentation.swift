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
    /// The statistics stand with privacy in the Mac's Settings window.
    public var settingsGroup: SettingsGroup { .privacy }
}
