// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

/// A new-mail notice as the engine answers it (`mail.new_notices`, `push.received`), by its number.
func mailNotice(
    _ number: Int, account: String = "a1", name: String? = "Bo", email: String = "bo@example.org",
    protected: Bool = false
) -> MailNotice {
    MailNotice(
        account: account, message: "m\(number)", from: MailAddress(name: name, email: email),
        subject: protected ? "" : "Subject \(number)", isProtected: protected, isFocused: true)
}

/// The local notices for one account's new mail, ported from the Swift engine's `NewMailPlan`.
@Suite struct NoticePlanTests {
    @Test func aProtectedMessageNeverShowsItsSubject() {
        var notice = mailNotice(4)
        notice.isProtected = true
        let notices = NoticePlan.plan([notice], accountName: "Home", protectedBody: "Krypterat") { "\($0) more" }
        #expect(notices.map(\.body) == ["Krypterat"])
    }

    @Test func oneMessageIsOneNotice() {
        let notices = NoticePlan.plan([mailNotice(4)], accountName: "Home") { "\($0) more" }
        #expect(
            notices == [
                PlannedNotice(
                    identifier: "outwright.mail.a1.m4", title: "Bo", body: "Subject 4", account: "a1", message: "m4")
            ])
    }

    @Test func aSenderWithoutANameShowsTheAddress() {
        let notices = NoticePlan.plan([mailNotice(1, name: nil)], accountName: "Home") { "\($0)" }
        #expect(notices.map(\.title) == ["bo@example.org"])
    }

    @Test func aSenderWithNothingShowsTheAccount() {
        let notices = NoticePlan.plan([mailNotice(1, name: " ", email: "")], accountName: "Home") { "\($0)" }
        #expect(notices.map(\.title) == ["Home"])
    }

    /// iOS stacks the last posted on top: the summary goes first, then the newest ten oldest first.
    @Test func moreThanTenGiveTheSummaryThenTheNewestTenOldestFirst() {
        let notices = NoticePlan.plan((1...12).map { mailNotice($0) }, accountName: "Home") { "\($0) more" }
        #expect(notices.count == 11)
        let summary = notices.first
        #expect(summary?.title == "2 more")
        #expect(summary?.message == nil)
        #expect(summary?.identifier == "outwright.mail.a1.more.m12")
        #expect(notices.dropFirst().compactMap(\.message) == (3...12).map { "m\($0)" })
    }

    @Test func nothingNewIsNoNotice() {
        #expect(NoticePlan.plan([], accountName: "Home") { "\($0)" }.isEmpty)
    }
}

private func many(_ count: Int) -> String { "\(count) new messages" }

/// A push's notification, worded from the notices `push.received` answered, ported from the Swift
/// engine's `NewMailNotice`.
@Suite struct PushNoticeTextTests {
    @Test func oneMessage() {
        let text = NoticePlan.pushText([mailNotice(3)], accountName: "Anna", many: many)
        #expect(text == PushNoticeText(title: "Bo", body: "Subject 3"))
    }

    @Test func severalNameTheNewest() {
        let notices = [mailNotice(2), mailNotice(4), mailNotice(9, name: "Cy")]
        let text = NoticePlan.pushText(notices, accountName: "Anna", many: many)
        #expect(text == PushNoticeText(title: "3 new messages", body: "Cy: Subject 9"))
    }

    @Test func anEncryptedMessageShowsNoSubject() {
        var secret = mailNotice(5)
        secret.subject = "Secret plans"
        secret.isProtected = true
        for notices in [[secret], [mailNotice(1), secret]] {
            let text = NoticePlan.pushText(notices, accountName: "Anna", protectedBody: "Encrypted message", many: many)
            #expect(text?.body.contains("Secret plans") == false)
            #expect(text?.title.contains("Secret plans") == false)
            #expect(text?.body.hasSuffix("Encrypted message") == true)
        }
    }

    @Test func noNameFallsBackToTheAddressThenTheAccount() {
        #expect(NoticePlan.pushText([mailNotice(1, name: nil)], accountName: "Anna", many: many)?.title == "bo@example.org")
        #expect(NoticePlan.pushText([mailNotice(1, name: " ", email: "")], accountName: "Anna", many: many)?.title == "Anna")
    }

    @Test func noNoticesNoText() {
        #expect(NoticePlan.pushText([], accountName: "Anna", many: many) == nil)
    }
}

/// What a tapped notification is: new mail (a local notice, or a push carrying its subscription
/// id), or not; and what a new-mail notice carries for its tap. Ported from `NewMailPlanTapTests`.
@Suite struct NoticePlanTapTests {
    @Test func userInfoNamesAccountAndMessage() {
        let info = NoticePlan.userInfo(account: "a1", message: "m42")
        #expect(info == ["account": "a1", "message": "m42"])
        #expect(NoticePlan.userInfo(account: "a1", message: nil) == ["account": "a1"])
    }

    @Test func aPushIsNewMail() {
        var info: [AnyHashable: Any] = NoticePlan.userInfo(account: "a1", message: "m42")
        info["s"] = "sub-1"
        info["aps"] = ["alert": ["loc-key": "push.newMail"]]
        #expect(NoticePlan.isNewMail(identifier: "1F2E3D4C-APNS", userInfo: info))
    }

    @Test func aLocalNoticeIsNewMailAndAReminderIsNot() {
        #expect(NoticePlan.isNewMail(identifier: NoticePlan.identifierPrefix + "x.4", userInfo: [:]))
        #expect(!NoticePlan.isNewMail(identifier: "outwright.reminder.1", userInfo: ["event": "e"]))
    }
}
