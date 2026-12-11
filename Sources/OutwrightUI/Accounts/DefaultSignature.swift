// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// The signature an account has until its owner writes one of their own: the phone's, which the
/// engine keeps as its own default (`default_signature`) and gives new accounts, accounts still
/// carrying an earlier default, and once the accounts without one; a setup never moves it.
@MainActor
public enum DefaultSignature {
    public nonisolated static var text: String {
        String(localized: "Sent from Outwright for iOS", bundle: .module)
    }
}

extension SettingsModel {
    /// Tells the engine the phone's default signature, in the interface's language, when it holds
    /// another: at every start of the engine. Not on the Mac, whose daemon has its own.
    func tellEngineTheDefaultSignature() async {
        guard app?.capabilities.tellsDefaultSignature == true else { return }
        let text = DefaultSignature.text
        let kept = await onEngine { client throws(ClientError) in try await client.setting("default_signature") }
        // Nothing set when the engine could not be asked; set when it holds another, or none.
        guard let answered = kept, answered?.string != text else { return }
        await onEngine { client throws(ClientError) in try await client.setSetting("default_signature", to: text) }
    }
}
