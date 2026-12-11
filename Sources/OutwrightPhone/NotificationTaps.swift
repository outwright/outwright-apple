// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import OutwrightUI
public import UserNotifications
import OutwrightClient

/// What can show a tapped notification's event or message: the model in front.
@MainActor
public protocol TapOpening: AnyObject {
    func showEvent(_ request: EventRequest)
    func showMessage(_ request: MessageRequest)
}

extension AppModel: TapOpening {}

/// What a tapped notification opens.
public enum NotificationTap: Sendable, Equatable {
    case message(MessageRequest)
    case event(EventRequest)
}

/// A tapped reminder opens its event's details (the engine's reminder info names the event and
/// occurrence) and a tapped new-mail notice its message; other notifications are left as they were.
/// A tap that comes before the model is made waits for it (`openPending`).
@MainActor
public final class NotificationTaps {
    /// The model in front, the sample's too.
    public var front: (any TapOpening)?
    /// A new-mail notice tapped before the model was made.
    private var pendingMessage: MessageRequest?
    /// A reminder tapped before the model was made.
    private var pendingEvent: EventRequest?

    public init() {}

    /// What a notification with `identifier` and `userInfo` opens when tapped; nil for one of
    /// another kind, or one that names nothing.
    public nonisolated static func tapped(identifier: String, userInfo: [AnyHashable: Any]) -> NotificationTap? {
        if NoticePlan.isNewMail(identifier: identifier, userInfo: userInfo) {
            return MessageRequest(userInfo: userInfo).map(NotificationTap.message)
        }
        guard identifier.hasPrefix(EventRequest.reminderPrefix) else { return nil }
        return EventRequest(userInfo: userInfo).map(NotificationTap.event)
    }

    /// How a notification that fires while the app is in front shows: a reminder as a banner too,
    /// anything else not at all (the app shows its new mail itself).
    public nonisolated static func presentation(identifier: String) -> UNNotificationPresentationOptions {
        identifier.hasPrefix(EventRequest.reminderPrefix) ? [.banner, .list, .sound] : []
    }

    /// Opens `tap` on the model in front, or keeps it until there is one.
    public func open(_ tap: NotificationTap) {
        switch tap {
        case .message(let request):
            if let front { front.showMessage(request) } else { pendingMessage = request }
        case .event(let request):
            if let front { front.showEvent(request) } else { pendingEvent = request }
        }
    }

    /// Opens what was tapped before there was a model in front: the message, then the event.
    public func openPending() {
        guard let front else { return }
        if let request = pendingMessage {
            pendingMessage = nil
            front.showMessage(request)
        }
        if let request = pendingEvent {
            pendingEvent = nil
            front.showEvent(request)
        }
    }
}
