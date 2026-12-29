// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightPhone
import OutwrightUI
import UIKit
import UserNotifications

/// The app's push, all of it the engine's (`push.*`): the app hands it the APNs token, renews it
/// from the front, and on the relay's wake renews it through the one-shot engine.
@MainActor
enum AppPush {
    /// The APNs device token of this launch, once APNs gave it: handed to the engine as soon as it
    /// runs.
    static var deviceToken: Data?

    /// What settings needs of the phone for the Notifications switch (`PhonePush.support`).
    static func support() -> PushSupport? {
        PhonePush.support(
            relay: BuildSettings.main.relay, container: PushPlaces.container,
            ask: {
                (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]))
                    ?? false
            },
            register: { UIApplication.shared.registerForRemoteNotifications() })
    }
}

/// Hands the APNs device token to the engine, from every launch, takes the relay's wake, and the
/// notifications' taps (`NotificationTaps`).
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        if !OutwrightApp.isSample, AppPush.support() != nil {
            application.registerForRemoteNotifications()
        }
        return true
    }

    func application(
        _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Task { @MainActor in
            AppPush.deviceToken = deviceToken
            await OutwrightApp.shared?.push.pushTokenArrived(deviceToken)
        }
    }

    func application(
        _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error
    ) {
        // No token: switching push on says it could not, and the next launch asks again.
        OutwrightApp.log?.note("push.register", PhoneLog.cause(error))
        Task { @MainActor in OutwrightApp.shared?.push.pushRegistrationFailed() }
    }

    /// The relay's background wake (`PhonePush.isWake`) a day before something of push lapses: push
    /// is renewed now, whenever it last was (`PhoneBackground.renewPushOnWake`).
    func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        guard PhonePush.isWake(userInfo) else { return .noData }
        return await OutwrightApp.renewPushOnWake() ? .newData : .noData
    }
}

/// A tapped notification opens what it names (`NotificationTaps`); a reminder that fires while the
/// app is in front is shown as a banner too.
extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let request = response.notification.request
        if let tap = NotificationTaps.tapped(identifier: request.identifier, userInfo: request.content.userInfo) {
            Task { @MainActor in OutwrightApp.taps.open(tap) }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(NotificationTaps.presentation(identifier: notification.request.identifier))
    }
}
