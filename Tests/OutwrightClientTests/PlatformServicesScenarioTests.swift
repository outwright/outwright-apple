// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Security
import Synchronization
import Testing
import UserNotifications

@testable import OutwrightClient

/// The keychain in memory, items by service and account; `locked` answers as a locked phone does.
private final class FakeKeychain: KeychainItems {
    let items = Mutex<[String: Data]>([:])
    let locked = Mutex(false)
    let calls = Mutex<[String]>([])

    private func key(_ service: String, _ account: String) -> String { service + "/" + account }

    func read(service: String, account: String) -> (status: Int32, data: Data?) {
        calls.withLock { $0.append("read") }
        if locked.withLock({ $0 }) { return (errSecInteractionNotAllowed, nil) }
        guard let data = items.withLock({ $0[key(service, account)] }) else { return (errSecItemNotFound, nil) }
        return (errSecSuccess, data)
    }

    func update(service: String, account: String, value: Data) -> Int32 {
        calls.withLock { $0.append("update") }
        return items.withLock { items in
            guard items[key(service, account)] != nil else { return errSecItemNotFound }
            items[key(service, account)] = value
            return errSecSuccess
        }
    }

    func add(service: String, account: String, value: Data) -> Int32 {
        calls.withLock { $0.append("add") }
        return items.withLock { items in
            guard items[key(service, account)] == nil else { return errSecDuplicateItem }
            items[key(service, account)] = value
            return errSecSuccess
        }
    }

    func delete(service: String, account: String) -> Int32 {
        calls.withLock { $0.append("delete") }
        return items.withLock { $0.removeValue(forKey: key(service, account)) == nil ? errSecItemNotFound : errSecSuccess }
    }

    func accounts(service: String) -> (status: Int32, accounts: [String]) {
        if locked.withLock({ $0 }) { return (errSecInteractionNotAllowed, []) }
        let prefix = service + "/"
        let found = items.withLock { $0.keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) } }
        return found.isEmpty ? (errSecItemNotFound, []) : (errSecSuccess, found)
    }
}

/// A keychain that refuses every change, answering `updates` to an update.
private struct RefusingKeychain: KeychainItems {
    var updates: Int32 = errSecInteractionNotAllowed

    func read(service: String, account: String) -> (status: Int32, data: Data?) { (errSecItemNotFound, nil) }
    func update(service: String, account: String, value: Data) -> Int32 { updates }
    func add(service: String, account: String, value: Data) -> Int32 { errSecInteractionNotAllowed }
    func delete(service: String, account: String) -> Int32 { errSecInteractionNotAllowed }
    func accounts(service: String) -> (status: Int32, accounts: [String]) { (errSecInteractionNotAllowed, []) }
}

/// Notifications in memory: the requests added, and what was removed.
private final class FakeNoticeCenter: NoticeCenter, @unchecked Sendable {
    private let lock = NSLock()
    private var addedRequests: [UNNotificationRequest] = []
    private(set) var removedPending: [String] = []
    private(set) var removedDelivered: [String] = []
    /// How `add` answers: nil at once, an error, or never.
    var answer: Answer = .done

    enum Answer { case done, refused, never }

    var added: [UNNotificationRequest] { lock.withLock { addedRequests } }

    func add(_ request: UNNotificationRequest, done: @escaping @Sendable ((any Error)?) -> Void) {
        lock.withLock { addedRequests.append(request) }
        switch answer {
        case .done: done(nil)
        case .refused: done(NSError(domain: "UNErrorDomain", code: 1))
        case .never: break
        }
    }

    func removePending(_ identifiers: [String]) { lock.withLock { removedPending += identifiers } }

    func removeDelivered(_ identifiers: [String]) { lock.withLock { removedDelivered += identifiers } }

    func delivered() async -> [DeliveredNotice] { [] }
}

/// How often the owner was asked to let Outwright notify.
private final class PermissionAsked: Sendable {
    let times = Mutex(0)
}


/// The system services the phone's engine reaches through the app: the keychain,
/// notifications and the local network.
@Suite struct PlatformServicesScenarioTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func notifier(
        _ center: FakeNoticeCenter, quiet: DoNotDisturb = DoNotDisturb(), asked: PermissionAsked = PermissionAsked(),
        log: PhoneLog? = nil
    ) -> PhoneNotifier {
        let now = now
        return PhoneNotifier(
            center: center, askOnce: { asked.times.withLock { $0 += 1 } }, doNotDisturb: { quiet }, now: { now },
            answerWithin: .zero, log: log)
    }

    @Test(.scenario) func theKeychainAndNotifications() async throws {
        try await step("a secret is kept and read back, missing is empty, a locked keychain says so, removing a removed secret is fine") {
            let keychain = FakeKeychain()
            let secrets = PhoneSecrets(items: keychain)
            try secrets.set("token", value: Data("abc".utf8))
            try #expect(secrets.get("token") == Data("abc".utf8))
            try secrets.set("token", value: Data("def".utf8))
            try #expect(secrets.get("token") == Data("def".utf8))
            try #expect(secrets.get("none").isEmpty)
            try secrets.remove("token")
            try #expect(secrets.get("token").isEmpty)
            try secrets.remove("token")

            try #expect(secrets.keys().isEmpty)
            for key in ["a", "b", "c"] { try secrets.set(key, value: Data(key.utf8)) }
            try secrets.remove("b")
            try #expect(secrets.keys().sorted() == ["a", "c"])
            try #expect(PhoneSecrets(items: keychain, service: "elsewhere").keys().isEmpty)
            #expect(throws: PlatformError.self) { try PhoneSecrets(items: RefusingKeychain()).keys() }

            keychain.locked.withLock { $0 = true }
            #expect(throws: PlatformError(text: PlatformCodes.locked)) { try secrets.get("token") }
            #expect(throws: PlatformError(text: PlatformCodes.locked)) { try secrets.keys() }
        }

        try await step("add keeps the first and says when one is there, a keychain that refuses and no key are errors") {
            let secrets = PhoneSecrets(items: FakeKeychain())
            try secrets.add("key", value: Data("first".utf8))
            #expect(throws: PlatformError(text: PlatformCodes.exists)) { try secrets.add("key", value: Data("second".utf8)) }
            try #expect(secrets.get("key") == Data("first".utf8))

            let refusing = PhoneSecrets(items: RefusingKeychain())
            #expect(throws: PlatformError.self) { try refusing.add("key", value: Data([1])) }
            #expect(throws: PlatformError.self) { try refusing.remove("token") }
            #expect(throws: PlatformError.self) { try refusing.set("token", value: Data([1])) }
            #expect(throws: PlatformError.self) {
                try PhoneSecrets(items: RefusingKeychain(updates: errSecItemNotFound)).set("token", value: Data([1]))
            }
            #expect(throws: PlatformError.self) { try secrets.get(nil) }
            #expect(throws: PlatformError.self) { try secrets.set(nil, value: Data()) }
            #expect(throws: PlatformError.self) { try secrets.set("token", value: nil) }
        }

        try await step("items are kept on this device alone") {
            let local = SystemKeychain().attributes(service: "s", account: "a", value: Data([1]))
            #expect(local[kSecAttrSynchronizable as String] == nil)
            #expect(local[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        }

        try await step("a keychain read is mapped from what the keychain answered") {
            let password = Data("pw".utf8)
            #expect(PlatformCodes.secretsRead(status: errSecSuccess, data: password) == .found(password))
            #expect(PlatformCodes.secretsRead(status: errSecSuccess, data: nil) == .missing)
            #expect(PlatformCodes.secretsRead(status: errSecSuccess, data: Data()) == .missing)
            #expect(PlatformCodes.secretsRead(status: errSecItemNotFound, data: nil) == .missing)
            // Locked (before the first unlock), never missing: the engine must not make a new secret.
            #expect(PlatformCodes.secretsRead(status: errSecInteractionNotAllowed, data: nil) == .locked)
            #expect(PlatformCodes.secretsRead(status: errSecAuthFailed, data: nil) == .failed(errSecAuthFailed))
        }

        try await step("a reminder is scheduled for its time, one whose time has passed is not shown late, under Do Not Disturb it comes quiet") {
            let center = FakeNoticeCenter()
            let asked = PermissionAsked()
            let fire = Int64(now.timeIntervalSince1970) + 600
            try notifier(center, asked: asked).schedule(
                "r1", atUnix: fire, title: "Lunch", body: "In 10 minutes", info: #"{"event":"e1"}"#)
            let request = try #require(center.added.first)
            #expect(request.identifier == "r1" && request.content.title == "Lunch")
            #expect(request.content.userInfo["event"] as? String == "e1")
            #expect(request.content.sound != nil)
            #expect((request.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval == 600)
            #expect(asked.times.withLock { $0 } == 1)

            try notifier(center).schedule("late", atUnix: Int64(now.timeIntervalSince1970) - 60, title: "Lunch", body: "", info: nil)
            #expect(center.added.count == 1)
            #expect(center.removedPending == ["late"])

            let quiet = DoNotDisturb(until: now.addingTimeInterval(3_600))
            try notifier(center, quiet: quiet).schedule("q1", atUnix: fire, title: "Lunch", body: "", info: nil)
            let silent = try #require(center.added.last)
            #expect(silent.content.interruptionLevel == .passive && silent.content.sound == nil)
            let ended = DoNotDisturb(until: now.addingTimeInterval(300))
            try notifier(center, quiet: ended).schedule("q2", atUnix: fire, title: "Lunch", body: "", info: nil)
            #expect(center.added.last?.content.sound != nil)
        }

        try await step("a refused reminder is noted with its code, no answer and no id are errors, a withdrawn one goes everywhere") {
            let folder = PhoneLogFolder()
            defer { folder.remove() }
            let center = FakeNoticeCenter()
            center.answer = .refused
            let fire = Int64(now.timeIntervalSince1970) + 600
            #expect(throws: PlatformError.self) {
                try notifier(center, log: folder.log).schedule("r1", atUnix: fire, title: "", body: "", info: nil)
            }
            #expect(folder.entries().map { $0?.cause } == ["UNErrorDomain 1"])
            center.answer = .never
            #expect(throws: PlatformError.self) { try notifier(center).schedule("r2", atUnix: fire, title: "", body: "", info: nil) }
            #expect(throws: PlatformError.self) { try notifier(center).schedule(nil, atUnix: fire, title: "", body: "", info: nil) }

            let other = FakeNoticeCenter()
            notifier(other).withdraw("r1")
            notifier(other).withdraw(nil)
            #expect(other.removedPending == ["r1"] && other.removedDelivered == ["r1"])
        }

        try await step("a reminder's times are written in the phone's language and clock, an all-day one names its day") {
            let past = Date(timeIntervalSince1970: 1_000_000)
            #expect(PlatformCodes.reminderDelay(fire: past.addingTimeInterval(-1), now: past) == nil)
            #expect(PlatformCodes.reminderDelay(fire: past, now: past) == nil)
            #expect(PlatformCodes.reminderDelay(fire: past.addingTimeInterval(90), now: past) == 90)

            let zone = try #require(TimeZone(identifier: "Europe/Stockholm"))
            // 2026-11-06 15:00 to 16:00 in Stockholm.
            let start = 1_793_973_600
            let info = ["start": "\(start)", "end": "\(start + 3600)", "place": "Room 4"]
            let before = Date(timeIntervalSince1970: TimeInterval(start - 7200))
            let american = PlatformCodes.reminderBody(info: info, fallback: "x", now: before, locale: Locale(identifier: "en_US"), zone: zone)
            let swedish = PlatformCodes.reminderBody(info: info, fallback: "x", now: before, locale: Locale(identifier: "sv_SE"), zone: zone)
            #expect(american.contains("3:00") && american.contains("PM") && american.hasSuffix("Room 4"))
            #expect(swedish.contains("15:00") && swedish.contains("16:00") && !swedish.contains("PM"))
            let earlier = Date(timeIntervalSince1970: TimeInterval(start - 86_400 * 2))
            let later = PlatformCodes.reminderBody(info: info, fallback: "x", now: earlier, locale: Locale(identifier: "en_US"), zone: zone)
            #expect(later.contains("Nov") && later.contains("6") && !american.contains("Nov"))

            let day = Date(timeIntervalSince1970: 1_793_952_000)
            let allDay = PlatformCodes.reminderBody(info: ["day": "2026-11-08"], fallback: "x", now: day, locale: Locale(identifier: "en_US"), zone: zone)
            #expect(allDay.contains("Nov") && allDay.contains("8") && !allDay.contains(":"))
            #expect(PlatformCodes.reminderBody(info: [:], fallback: "09:00–10:00", now: day, locale: .current, zone: zone) == "09:00–10:00")
            #expect(PlatformCodes.reminderBody(info: ["start": "x", "end": "1"], fallback: "kept", now: day, locale: .current, zone: zone) == "kept")
        }

        try await step("the never-asked owner is asked once per process, an answered one never, asking waits for no answer") {
            final class System: Sendable {
                let reads = Mutex<[@Sendable (Bool) -> Void]>([])
                let questions = Mutex(0)
                let open = Mutex<[@Sendable (Bool) -> Void]>([])

                func owner(allows: Bool) {
                    let waiting = open.withLock { open in
                        defer { open = [] }
                        return open
                    }
                    for answered in waiting { answered(allows) }
                }

                func answer(notDetermined: Bool) {
                    let waiting = reads.withLock { reads in
                        defer { reads = [] }
                        return reads
                    }
                    for read in waiting { read(notDetermined) }
                }

                var permission: NotificationPermission {
                    NotificationPermission(
                        readStatus: { answer in self.reads.withLock { $0.append(answer) } },
                        ask: { answered in
                            self.questions.withLock { $0 += 1 }
                            self.open.withLock { $0.append(answered) }
                        })
                }
            }
            let system = System()
            let permission = system.permission
            // The settings never answer while askOnce runs: it returns all the same, nothing asked yet.
            permission.askOnce()
            #expect(system.questions.withLock { $0 } == 0)
            system.answer(notDetermined: true)
            permission.askOnce()
            permission.askOnce()
            system.answer(notDetermined: true)
            #expect(system.questions.withLock { $0 } == 1)
            #expect(system.reads.withLock { $0.isEmpty })

            let answered = System()
            let known = answered.permission
            known.askOnce()
            answered.answer(notDetermined: false)
            #expect(answered.questions.withLock { $0 } == 0)

            // The owner's yes is acted on (the reminders handed over again, #322); a no is not.
            for allows in [true, false] {
                let asking = System()
                let question = asking.permission
                let acted = Mutex(0)
                question.whenGranted { acted.withLock { $0 += 1 } }
                question.askOnce()
                asking.answer(notDetermined: true)
                asking.owner(allows: allows)
                #expect(acted.withLock { $0 } == (allows ? 1 : 0), "allowed \(allows)")
            }
        }

        try await step("notification info round-trips and drops what is not text, the local network advertises only a name and a port") {
            #expect(PlatformCodes.notificationInfo(#"{"account":"a1","event":"e3","n":4}"#) == ["account": "a1", "event": "e3"])
            #expect(PlatformCodes.notificationInfo("not json").isEmpty)
            #expect(PlatformCodes.notificationInfo(String(repeating: "x", count: 10_000)).isEmpty)

            let neighbours = BonjourNeighbours()
            #expect(throws: PlatformError.self) { try neighbours.advertise(nil, port: 4_000) }
            #expect(throws: PlatformError.self) { try neighbours.advertise("phone", port: 0) }
            #expect(throws: PlatformError.self) { try neighbours.advertise("phone", port: 65_536) }
            #expect(BonjourNeighbours.browseType("_outwright-setup._tcp.") == "_outwright-setup._tcp")
            #expect(BonjourNeighbours.browseType("_outwright-setup._tcp") == "_outwright-setup._tcp")
            #expect(throws: PlatformError.self) { try BonjourNeighbours().browse(nil) { _, _, _ in } }
        }

        try await step("the engine's home is kept out of the phone's backups, again harmlessly, and no folder is no exclusion") {
            let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: home) }
            func excluded() throws -> Bool? {
                var url = home
                url.removeAllCachedResourceValues()
                return try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
            }
            try #expect(excluded() != true)
            let backups = PhoneBackups()
            try backups.exclude(home.path(percentEncoded: false))
            try #expect(excluded() == true)
            try backups.exclude(home.path(percentEncoded: false))
            try #expect(excluded() == true)
            #expect(throws: PlatformError.self) { try backups.exclude(nil) }
            #expect(throws: PlatformError.self) { try backups.exclude(home.appending(path: "gone").path(percentEncoded: false)) }
        }
    }
}
