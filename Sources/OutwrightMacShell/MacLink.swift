// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightUI

/// What a link opened on the app opens: one of the app's own `outwright:` links, as the daemon opens
/// one when its notice is clicked (a new-mail notice's message, its account's Inbox for the summary
/// of many, a reminder's event), or a `mailto:` link another app opened (a new message in a compose
/// window). Any other link opens nothing.
public enum MacLink: Sendable, Equatable {
    case message(MessageRequest)
    case event(EventRequest)
    /// A mailto link another app opened, as it came.
    case compose(mailto: String)

    /// The link the daemon opened, or a mailto link another app opened; nil for any other.
    public init?(url: URL) {
        if url.scheme?.lowercased() == "mailto" {
            self = .compose(mailto: url.absoluteString)
            return
        }
        guard url.scheme == "outwright", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        var info: [AnyHashable: Any] = [:]
        for item in parts.queryItems ?? [] {
            if let value = item.value { info[item.name] = value }
        }
        switch url.host() {
        case "message":
            guard let request = MessageRequest(userInfo: info) else { return nil }
            self = .message(request)
        case "event":
            guard let request = EventRequest(userInfo: info) else { return nil }
            self = .event(request)
        default:
            return nil
        }
    }
}
