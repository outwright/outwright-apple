// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

extension UsageModel {
    /// The What's new version seen before this launch: read once a run, before What's new records this
    /// launch's version.
    var launchLastSeen: String? {
        captureLaunchLastSeen()
        return launchPromptState.lastSeen
    }

    /// Reads the What's new version seen before this launch, once a run.
    func captureLaunchLastSeen() {
        guard !launchPromptState.lastSeenRead else { return }
        launchPromptState.lastSeenRead = true
        launchPromptState.lastSeen = whatsNewState.defaults.string(forKey: SettingsKeys.whatsNewSeen)
    }

    /// Has every launch screen settle what this launch is, once a run, before What's new records it: the
    /// accounts are read by then.
    func settleLaunchPrompts() {
        guard let app, !launchPromptState.settled, app.engineAccountsRead else { return }
        launchPromptState.settled = true
        let facts = launchFacts(app)
        let reads = app.modules.launchPrompts.compactMap { $0.settle(facts) }
        guard !reads.isEmpty else { return }
        // The prompts are asked once what they decide by is read.
        launchPromptState.preparing = true
        launchPromptState.preparation = Task { [weak self] in
            for read in reads { await read.value }
            self?.launchPromptState.preparing = false
            self?.considerLaunchPrompt()
        }
    }

    private func launchFacts(_ app: AppModel) -> LaunchFacts {
        LaunchFacts(lastSeen: launchLastSeen, hasAccounts: !app.heldAccounts.isEmpty, mac: app.capabilities.windows)
    }

    /// Puts up the first module's launch screen that wants this launch: once What's new has decided and
    /// is closed and what the prompts' settles read is in, and on the same terms (it is on, the
    /// accounts are read, nothing else is in front). The modules are asked once a run.
    public func considerLaunchPrompt() {
        guard let app, whatsNewState.enabled, whatsNewState.decided, whatsNew == nil, launchPrompt == nil,
              !launchPromptState.done, !launchPromptState.preparing, app.engineAccountsRead,
              canPresentWhatsNew
        else { return }
        launchPromptState.done = true
        let facts = launchFacts(app)
        guard let prompt = app.modules.launchPrompts.first(where: { $0.wants(facts) }) else { return }
        launchPrompt = LaunchPromptSheet(id: prompt.id)
    }

    /// The launch screen closed itself.
    public func launchPromptClosed() {
        launchPrompt = nil
    }
}
