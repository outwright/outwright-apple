// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import UserNotifications

/// Runs when a push comes: what it does is OutwrightClient's `PushReception`; this is its principal
/// class, its words, the app's requests for the home (a Darwin notification under the app group), and
/// the one-shot engine of this build's composition on the app group's home.
final class NotificationService: UNNotificationServiceExtension {
    private let reception = PushReception(
        words: PushWords(
            protectedBody: String(localized: "push.encrypted"),
            nothingNew: PushNoticeText(
                title: String(localized: "push.nothingNew.title"), body: String(localized: "push.nothingNew.body"))
        ) { count in
            String(localized: "push.newMessages \(count)")
        },
        hasContainer: { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil },
        homeRequests: EngineBuild.value("OutwrightAppGroup").map {
            DarwinHomeRequests(appGroup: $0) as any HomeRequests
        } ?? NoHomeRequests(),
        log: PhoneLog.at(appGroup: EngineBuild.value("OutwrightAppGroup")),
        open: { appGroup in await NotificationService.open(appGroup: appGroup) })

    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        reception.receive(
            request.content, id: request.identifier, appGroup: EngineBuild.value("OutwrightAppGroup"),
            deliver: contentHandler)
    }

    override func serviceExtensionTimeWillExpire() {
        reception.timeWillExpire()
    }

    /// The one-shot engine on the app group's home; held while the app's engine has it.
    private static func open(appGroup: String) async -> EngineOpening {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let services = ExtensionComposition.services() else {
                    continuation.resume(returning: .failed(cause: "noServices"))
                    return
                }
                do throws(EngineHostError) {
                    let home = try EngineHost.home(appGroup: appGroup)
                    let host = try EngineHost.once(build: ExtensionComposition.build, services: services, home: home)
                    let connection = try host.connection()
                    continuation.resume(returning: .opened(connection) { host.close() })
                } catch .running {
                    continuation.resume(returning: .held)
                } catch {
                    continuation.resume(returning: .failed(cause: PhoneLog.cause(error)))
                }
            }
        }
    }
}
