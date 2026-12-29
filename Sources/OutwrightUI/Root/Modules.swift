// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// What a build is made of beyond the open core: the providers and hooks its composition
/// registers at launch. Each build's spec adds exactly one composition; the shared code asks
/// this and never names a module.
public struct Modules {
    /// The build's optional statistics, fed what the app sees, and its consent/settings presentation.
    public var usage: (any UsageFeed)?
    public var usagePresentation: (any UsagePresentation)?

    /// The providers accounts can be added with, besides the standard one.
    public var providers: [any AccountProvider] = []

    /// The screens of each protection, the first being the one a new message is protected with; empty:
    /// no mail protection in this build.
    public var protectionScreens: [any ProtectionUI] = []
    /// What the modules add to an attachment's menu.
    public var attachmentActions: [any AttachmentAction] = []
    /// Sections the modules add to an account's settings.
    public var accountSections: [any AccountSection] = []
    /// The advanced settings the modules offer per account (Settings › Advanced).
    public var advancedAccountSettings: [any AdvancedAccountSetting] = []
    /// What this build offers to whom; nil: everything is included.
    public var offering: (any Offering)?
    /// Sections the modules add to the app's Settings.
    public var settingsSections: [any SettingsSection] = []
    /// What the modules report needs the owner's attention, per account.
    public var attention: [any AccountAttention] = []
    /// Lines the modules show at the top of Settings while they have something to say.
    public var settingsBanners: [any SettingsBanner] = []
    /// What keeps the owner's setup in step between devices; nil: nothing does, and Settings' Back up
    /// and move is the way to another device.
    public var setupKeeping: (any SetupKeeping)?
    /// What brings the owner's setup back at the first run before Add account; nil: nothing does.
    public var firstRunRestore: (any FirstRunRestore)?
    /// The licence texts of the libraries the modules bring into the binary, shown in Settings'
    /// Licences with the app's own.
    public var licences: [LicenceText] = []
    /// What the modules say about removing an account: a line for the confirmation, or a refusal.
    public var removalNotes: [any AccountRemovalNotes] = []
    /// Where a fault on our side is reported (`Faults`); nil: nowhere (the open build).
    public var faults: Faults?

    /// The help topics the modules bring, shown in Settings' Help and by "Learn more"; empty: the
    /// build has no help yet, and shows no Help entry.
    public var helpTopics: [HelpTopic] = []
    /// Whether any module registers a help topic.
    public var hasHelp: Bool { !helpTopics.isEmpty }
    /// What the modules add to Help (`HelpItem`), in their order; empty: nothing beyond the topics.
    public var helpItems: [any HelpItem] = []
    /// The screens the modules put up at launch, after What's new (`LaunchPrompt`), asked in their order.
    public var launchPrompts: [any LaunchPrompt] = []

    public init(providers: [any AccountProvider] = [], protectionScreens: [any ProtectionUI] = []) {
        self.providers = providers
        self.protectionScreens = protectionScreens
    }

    /// The screens of the protection the engine names (`openpgp`, `smime`; nil: the first, for what
    /// names none).
    @MainActor public func screens(for id: String?) -> (any ProtectionUI)? {
        guard let id else { return protectionScreens.first }
        return protectionScreens.first { $0.protection == id }
    }
}
