// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightUI

/// What one of the app's own `outwright:` links opens: the daemon opens one when its notice is
/// clicked, a new-mail notice's message (its account's Inbox for the summary of many) or a
/// reminder's event. Any other link opens nothing.
public enum MacLink: Sendable, Equatable {
    case message(MessageRequest)
    case event(EventRequest)

    /// The link the daemon opened; nil for any other.
    public init?(url: URL) {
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
