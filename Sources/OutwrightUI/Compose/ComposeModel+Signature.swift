// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// The sender's signature in a message: the engine puts it in the HTML a message starts with, in
/// its marked place (`div#Signature`), and gives it alone too; the editor swaps it there when
/// another account or address is chosen, puts nothing back when the owner removed it, and adds it
/// at the end when the message started without one.
extension ComposeModel {
    /// The start's signature as HTML.
    static func signature(of start: ComposeStart) -> String {
        start.signatureHTML
    }

    /// Another account or address was chosen: its signature (asked of the engine once) takes the
    /// place of the last one's.
    func swapSignature(from old: ComposeSender) {
        guard !isStarting else { return }
        let chosen = sender
        let previous = signatureSwap
        signatureSwap = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if self.signatures[chosen] == nil {
                // Not had (the engine did not answer): nothing is swapped and nothing kept, so the
                // next choice of it asks again.
                guard let start = try? await self.client.compose(
                    .new, account: chosen.account, from: chosen.address.isEmpty ? nil : chosen.address)
                else {
                    // Said in the sheet, unless another choice came meanwhile.
                    if self.sender == chosen { self.signatureNotChanged = true }
                    return
                }
                self.signatures[chosen] = Self.signature(of: start)
            }
            // Chosen again meanwhile: the later swap goes on from here.
            guard self.sender == chosen, let new = self.signatures[chosen], let editor = self.editor else { return }
            let shown = self.signatureIn ?? old
            // A message that started without one gets the one chosen; one the owner removed stays out.
            if self.signatures[shown] != new {
                editor.replaceSignature(html: new, addingWhenMissing: !self.hadSignature)
                // One is in the body now: from here, a body without one is one the owner removed it from.
                if !new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { self.hadSignature = true }
            }
            self.signatureIn = chosen
            self.signatureNotChanged = false
        }
    }
}
