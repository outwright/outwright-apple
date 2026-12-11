// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import OutwrightClient

/// Why a message could not be sent or kept.
public enum ComposeError: Error, Sendable, Equatable {
    case noRecipients
    /// The account has no Drafts folder yet (its folders were never read).
    case noDraftsFolder
    /// The engine did not keep it (it could not be reached, or failed).
    case store
    /// The engine did not answer a write: it may have kept or sent the message, so it is not written
    /// again from this sheet.
    case notConfirmed
    /// The message could not be written (it is too large).
    case tooLarge
    /// The message could not be written for another reason (an address or id it cannot carry).
    case notWritable
    /// Typed into a recipient line and not an address: nothing was sent.
    case notAnAddress(String)
    /// The message is to be protected and these recipients can't receive it, or the engine asks the
    /// owner's word to send it unencrypted: the owner chooses what to do (`ProtectionChoice`) and
    /// sends again.
    case needsProtectionChoice(missing: [MailAddress])
    /// The message is to be protected and the protection can't protect it from this account now: the
    /// owner may send it unprotected (`ProtectionChoice.sendPlain`) or keep it.
    case protectionUnavailable
    /// Another send is waiting for the protection's answer, or the message is already queued to be
    /// sent; this one did nothing.
    case alreadySending
}

/// The recipient lines of a message.
public enum RecipientList: Hashable, Sendable {
    case to, cc, bcc
}
