// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient
import UserNotifications

extension AppModel {
    /// The app icon shows the unread mail in every Inbox from now on (`mail.unread_count`), only
    /// Focused while Focused Inbox is on, which the engine is told first; called again when that
    /// setting changes. Counted again after each mail broadcast.
    public func showBadge(defaults: UserDefaults = .standard) {
        let focusedOnly = defaults.object(forKey: SettingsKeys.focusedInbox) as? Bool ?? true
        badgeFocusedOnly = focusedOnly
        badgeShown = true
        countBadge(tellingFocus: true)
    }

    /// Counts the badge again, one count at a time: a count asked for while one runs follows it,
    /// and those asked for while one waits are that one.
    func countBadge(tellingFocus: Bool = false) {
        guard badgeShown, tellingFocus || !badgeWaiting else { return }
        badgeWaiting = true
        let previous = badgeWatch
        let setBadge = setBadge
        badgeWatch = Task {
            await previous?.value
            badgeWaiting = false
            let focusedOnly = badgeFocusedOnly
            if tellingFocus {
                await onEngine { client throws(ClientError) in try await client.setSetting("focused", to: focusedOnly) }
            }
            guard let count = await onEngine({ client throws(ClientError) in try await client.unreadCount() }) else {
                return
            }
            await setBadge(count)
        }
    }

    /// Where the app announces new mail (`PlatformCapabilities.announcesNewMail`, the phone), claims
    /// the new Inbox mail while the engine runs (`NewMailClaims`: accounts with push on are
    /// left to their pushes, only Focused mail while Focused Inbox is on) and posts its notices,
    /// one claim at a time: one asked for while one runs follows it, and those asked for while one
    /// waits are that one. In front iOS shows none of them (`willPresent`); claimed, none is
    /// announced again by a background refresh or the notification extension.
    func announceNewMail(defaults: UserDefaults = .standard) {
        guard capabilities.announcesNewMail, !noticeWaiting else { return }
        noticeWaiting = true
        let previous = noticeWatch
        let post = postNotices
        noticeWatch = Task {
            await previous?.value
            noticeWaiting = false
            let accounts = engineAccounts
            let focusedOnly = defaults.object(forKey: SettingsKeys.focusedInbox) as? Bool ?? true
            guard let batches = await onEngine({ client throws(ClientError) in
                await NewMailClaims.claim(on: client, accounts: accounts, focusedOnly: focusedOnly)
            }), !batches.isEmpty else { return }
            await post(Self.plannedNotices(batches, doNotDisturb: push.doNotDisturbValue, at: now()))
        }
    }

    /// The local notices of claimed new mail, in posting order, in the app's words; none while the
    /// bell's Do Not Disturb is on (the mail is claimed all the same, so it is not announced later),
    /// as main did.
    public static func plannedNotices(
        _ batches: [AccountNotices], doNotDisturb: DoNotDisturb = DoNotDisturbDefaults.load(), at now: Date = Date()
    ) -> [PlannedNotice] {
        guard !doNotDisturb.isActive(at: now) else { return [] }
        let protectedBody = String(localized: "Encrypted message", bundle: .module)
        return batches.flatMap { batch in
            NoticePlan.plan(batch.notices, accountName: batch.name, protectedBody: protectedBody) { count in
                String(localized: "\(count) more new messages", bundle: .module)
            }
        }
    }

    /// Sets the app icon's number; nothing outside an app bundle (a test run).
    nonisolated static func setBadgeCount(_ count: Int) async {
        guard ["app", "appex"].contains(Bundle.main.bundleURL.pathExtension) else { return }
        try? await UNUserNotificationCenter.current().setBadgeCount(count)
    }

    /// A tapped new-mail notice, on the Mail tab: its message opens in the list's place (where there
    /// are windows, the Mac, in a window of its own, as a double-click opens it); the summary of many
    /// opens its account's Inbox. A sheet in front stays, with the mail behind it.
    public func showMessage(_ request: MessageRequest) {
        if capabilities.windows, let message = request.message {
            openMessageWindow(message)
            return
        }
        selectedTab = .mail
        isDrawerOpen = false
        if let message = request.message {
            messageToOpen = message
        } else if let account = request.account,
            let engine = engineAccounts.first(where: { $0.id.caseInsensitiveCompare(account) == .orderedSame }) {
            let inbox = engineFolders.first { $0.account == engine.id && $0.kind == .inbox }
            if let inbox { scope = .folder(inbox.id) }
        }
    }
}

/// The app's new-mail notices as local notifications under the app's own name, shown at once, in
/// the order given; under the bell's Do Not Disturb none are planned (`AppModel.plannedNotices`).
/// The phone's: on the Mac the daemon posts them. Outside an app bundle (a test run) there is no
/// notification centre, and nothing is posted. A notice the centre refuses is noted in `log`.
public enum NewMailPosting {
    public static func post(_ notices: [PlannedNotice], log: PhoneLog? = nil) async {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        await post(notices, center: SystemNoticeCenter(), log: log)
    }

    static func post(_ notices: [PlannedNotice], center: any NoticeCenter, log: PhoneLog?) async {
        for (index, notice) in notices.enumerated() {
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            content.threadIdentifier = notice.account
            content.userInfo = NoticePlan.userInfo(account: notice.account, message: notice.message)
            if index == notices.count - 1 {
                // One sound for the lot: the last, newest notice's.
                content.sound = .default
            }
            let request = UNNotificationRequest(identifier: notice.identifier, content: content, trigger: nil)
            let refusal = await withCheckedContinuation { (added: CheckedContinuation<(any Error)?, Never>) in
                center.add(request) { added.resume(returning: $0) }
            }
            if let refusal { log?.note("newMail.post", PhoneLog.cause(refusal)) }
        }
    }
}
