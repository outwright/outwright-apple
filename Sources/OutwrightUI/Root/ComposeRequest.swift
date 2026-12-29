// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient

/// The app's tabs.
public enum Tab: Hashable, Sendable {
    case mail, calendar, contacts
}

/// A request to open the compose sheet.
public struct ComposeRequest: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case new
        /// A reply to the message with this engine id; and so on.
        case reply(String)
        case replyAll(String)
        case forward(String)
        case draft(String)
        /// A new message to one address (from a person card).
        case to(OutwrightClient.MailAddress)
        /// A new message to an event's people, about it (Email attendees).
        case people([OutwrightClient.MailAddress], subject: String)
        /// A new message from a mailto link another app opened, as it came (the engine reads it).
        case mailto(String)
    }

    public let id: UUID
    public let kind: Kind

    public init(id: UUID = UUID(), kind: Kind) {
        self.id = id
        self.kind = kind
    }
}
