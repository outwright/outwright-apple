// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI

/// What a launch screen is decided by: the What's new version seen before this launch (nil: none
/// kept), whether the engine has accounts, and whether this is the Mac app.
public struct LaunchFacts: Sendable, Equatable {
    public var lastSeen: String?
    public var hasAccounts: Bool
    public var mac: Bool

    public init(lastSeen: String?, hasAccounts: Bool, mac: Bool) {
        self.lastSeen = lastSeen
        self.hasAccounts = hasAccounts
        self.mac = mac
    }
}

/// A screen a module puts up at launch (`Modules.launchPrompts`), after What's new, when it wants to.
/// It is asked once a run, and closes only by its own buttons (`close`).
@MainActor public protocol LaunchPrompt: AnyObject {
    /// Stable: the sheet's identity.
    var id: String { get }
    /// Settles what this launch is, once a run, before What's new records it as seen: a decision kept
    /// here holds even when the run ends before the screen could go up. What it hands back is a read
    /// `wants` decides by: the launch asks no screen before it is done. Nil: nothing to wait for.
    func settle(_ facts: LaunchFacts) -> Task<Void, Never>?
    /// Whether it goes up on this launch.
    func wants(_ facts: LaunchFacts) -> Bool
    /// The screen; `close` takes it down.
    func content(app: AppModel, close: @escaping () -> Void) -> AnyView
}

/// The launch screen on screen, by its prompt's id.
public struct LaunchPromptSheet: Identifiable, Equatable, Sendable {
    public let id: String
}

/// What a run has decided about launch screens.
public struct LaunchPromptState {
    /// The What's new version seen before this launch, read before What's new records this one.
    var lastSeen: String?
    var lastSeenRead = false
    /// The prompts were settled this run.
    var settled = false
    /// The prompts were asked this run.
    var done = false
    /// What the prompts' settles read, waited for before they are asked; nil when there was none.
    var preparation: Task<Void, Never>?
    /// The prompts' settles are still reading.
    var preparing = false
}
