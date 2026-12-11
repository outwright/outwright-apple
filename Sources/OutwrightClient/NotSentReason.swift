// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// Why the server refused a draft for good (a row's `not_sent`); `unknown` for a reason this client
/// does not know.
public enum NotSentReason: String, Sendable, Equatable {
    case recipientRefused = "recipient_refused"
    case messageRefused = "message_refused"
    case invalidRecipient = "invalid_recipient"
    case addressNeedsSMTPUTF8 = "address_needs_smtputf8"
    case protectionUnavailable = "protection_unavailable"
    case protectionKeyMissing = "protection_key_missing"
    case draftUnreadable = "draft_unreadable"
    /// It goes out from an address the account no longer sends from.
    case senderUnknown = "sender_unknown"
    /// A signed or encrypted message too large for the account to send as made (Graph's limit).
    case protectedTooLarge = "protected_too_large"
    /// A signed or encrypted message with Bcc recipients, which the account can't send (Graph).
    case protectedBcc = "protected_bcc"
    /// The server never confirmed the send, and it may have gone: it is not sent again unasked.
    case maybeSent = "maybe_sent"
    /// A message only SMTP can carry (a large signed or encrypted one), from a mailbox with SMTP
    /// turned off: the owner turns SMTP on for the account.
    case submissionOff = "submission_off"
    /// A message only SMTP can carry, from an account whose sign-in never allowed it: the owner
    /// signs in again.
    case submissionNotGranted = "submission_not_granted"
    case unknown
}
