// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import CryptoKit
import DeviceCheck
import Foundation
import Security
import Synchronization
import Testing
import UserNotifications

@testable import OutwrightClient

/// The keychain in memory, items by service and account; `locked` answers as a locked phone does.
final class FakeKeychain: KeychainItems {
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
}

/// A keychain that refuses every change, answering `updates` to an update.
struct RefusingKeychain: KeychainItems {
    var updates: Int32 = errSecInteractionNotAllowed

    func read(service: String, account: String) -> (status: Int32, data: Data?) { (errSecItemNotFound, nil) }
    func update(service: String, account: String, value: Data) -> Int32 { updates }
    func add(service: String, account: String, value: Data) -> Int32 { errSecInteractionNotAllowed }
    func delete(service: String, account: String) -> Int32 { errSecInteractionNotAllowed }
}

@Suite struct PhoneSecretsTests {
    @Test func aSecretIsKeptAndReadBack() throws {
        let secrets = PhoneSecrets(items: FakeKeychain())
        try secrets.set("token", value: Data("abc".utf8))
        #expect(try secrets.get("token") == Data("abc".utf8))
        try secrets.set("token", value: Data("def".utf8))
        #expect(try secrets.get("token") == Data("def".utf8))
    }

    @Test func aMissingSecretIsEmpty() throws {
        #expect(try PhoneSecrets(items: FakeKeychain()).get("none").isEmpty)
    }

    @Test func aLockedKeychainSaysSo() {
        let keychain = FakeKeychain()
        keychain.locked.withLock { $0 = true }
        #expect(throws: PlatformError(text: PlatformCodes.locked)) { try PhoneSecrets(items: keychain).get("token") }
    }

    @Test func aRemovedSecretIsGoneAndRemovingNothingIsFine() throws {
        let secrets = PhoneSecrets(items: FakeKeychain())
        try secrets.set("token", value: Data("abc".utf8))
        try secrets.remove("token")
        #expect(try secrets.get("token").isEmpty)
        try secrets.remove("token")
    }

    @Test func aKeychainThatWillNotRemoveIsAnError() {
        #expect(throws: PlatformError.self) { try PhoneSecrets(items: RefusingKeychain()).remove("token") }
    }

    @Test func aKeychainThatWillNotStoreIsAnError() {
        #expect(throws: PlatformError.self) { try PhoneSecrets(items: RefusingKeychain()).set("token", value: Data([1])) }
        #expect(throws: PlatformError.self) {
            try PhoneSecrets(items: RefusingKeychain(updates: errSecItemNotFound)).set("token", value: Data([1]))
        }
    }

    @Test func anAddKeepsTheFirstAndSaysWhenOneIsThere() throws {
        let secrets = PhoneSecrets(items: FakeKeychain())
        try secrets.add("key", value: Data("first".utf8))
        #expect(throws: PlatformError(text: PlatformCodes.exists)) { try secrets.add("key", value: Data("second".utf8)) }
        #expect(try secrets.get("key") == Data("first".utf8))
        #expect(throws: PlatformError.self) { try PhoneSecrets(items: RefusingKeychain()).add("key", value: Data([1])) }
    }

    @Test func noKeyIsRefused() {
        let secrets = PhoneSecrets(items: FakeKeychain())
        #expect(throws: PlatformError.self) { try secrets.get(nil) }
        #expect(throws: PlatformError.self) { try secrets.set(nil, value: Data()) }
        #expect(throws: PlatformError.self) { try secrets.set("token", value: nil) }
    }
}

/// App Attest in memory.
final class FakeAttestService: AttestService {
    let supported: Bool
    let generated = Mutex(0)
    let hashes = Mutex<[Data]>([])
    let fails = Mutex(false)
    /// While set, what every attestation and assertion fails with.
    let failure = Mutex<PlatformError?>(nil)

    init(supported: Bool = true) {
        self.supported = supported
    }

    var isSupported: Bool { supported }

    func generateKey() async throws(PlatformError) -> String {
        generated.withLock { $0 += 1 }
        return "new-key"
    }

    func attestKey(_ keyID: String, clientDataHash: Data) async throws(PlatformError) -> Data {
        if let failure = failure.withLock({ $0 }) { throw failure }
        if fails.withLock({ $0 }) { throw PlatformError(text: "no") }
        hashes.withLock { $0.append(clientDataHash) }
        return Data("attestation".utf8)
    }

    func generateAssertion(_ keyID: String, clientDataHash: Data) async throws(PlatformError) -> Data {
        if let failure = failure.withLock({ $0 }) { throw failure }
        if fails.withLock({ $0 }) { throw PlatformError(text: "no") }
        hashes.withLock { $0.append(clientDataHash) }
        return Data("assertion".utf8)
    }
}

@Suite struct PhoneAttesterTests {
    @Test func theKeptKeyIsUsed() throws {
        let keychain = FakeKeychain()
        let service = FakeAttestService()
        let attester = PhoneAttester(items: keychain, service: "attest", attest: service)
        _ = keychain.add(service: "attest", account: PhoneAttester.slot, value: Data("kept".utf8))
        #expect(try attester.keyID() == "kept")
        #expect(service.generated.withLock { $0 } == 0)
    }

    @Test func withoutAKeyANewOneIsMadeAndKept() throws {
        let keychain = FakeKeychain()
        let service = FakeAttestService()
        let attester = PhoneAttester(items: keychain, service: "attest", attest: service)
        #expect(try attester.keyID() == "new-key")
        #expect(try attester.keyID() == "new-key")
        #expect(service.generated.withLock { $0 } == 1)
    }

    @Test func aLockedKeychainNeverReplacesTheKey() {
        let keychain = FakeKeychain()
        keychain.locked.withLock { $0 = true }
        let service = FakeAttestService()
        let attester = PhoneAttester(items: keychain, service: "attest", attest: service)
        #expect(throws: PlatformError.self) { try attester.keyID() }
        #expect(service.generated.withLock { $0 } == 0)
    }

    /// A key that could not be kept is not handed out: the relay would know a key the device loses.
    @Test func testAttesterKeychainFailureThrows() {
        let service = FakeAttestService()
        let attester = PhoneAttester(items: RefusingKeychain(), service: "attest", attest: service)
        #expect(throws: PlatformError.self) { try attester.keyID() }
    }

    @Test func withoutAppAttestThereIsNoKey() {
        let attester = PhoneAttester(items: FakeKeychain(), service: "attest", attest: FakeAttestService(supported: false))
        #expect(throws: PlatformError.self) { try attester.keyID() }
    }

    @Test func theChallengeIsHashedAsTheRelayChecksIt() throws {
        let service = FakeAttestService()
        let attester = PhoneAttester(items: FakeKeychain(), service: "attest", attest: service)
        #expect(try attester.attest("key", challenge: "c1") == Data("attestation".utf8))
        #expect(try attester.assert("key", challenge: "c2") == Data("assertion".utf8))
        let expected = ["c1", "c2"].map { Data(SHA256.hash(data: Data($0.utf8))) }
        #expect(service.hashes.withLock { $0 } == expected)
    }

    @Test func aFailedAttestationIsAnError() {
        let service = FakeAttestService()
        service.fails.withLock { $0 = true }
        let attester = PhoneAttester(items: FakeKeychain(), service: "attest", attest: service)
        #expect(throws: PlatformError.self) { try attester.attest("key", challenge: "c1") }
        #expect(throws: PlatformError.self) { try attester.assert("key", challenge: "c1") }
        #expect(throws: PlatformError.self) { try attester.attest(nil, challenge: "c1") }
    }

    /// The code at the end of a failure's text, as the engine reads it.
    private func code(_ error: PlatformError) -> String? {
        guard error.text.hasSuffix("]"), let open = error.text.lastIndex(of: "[") else { return nil }
        return String(error.text[error.text.index(after: open)..<error.text.index(before: error.text.endIndex)])
    }

    @Test func eachDeviceCheckErrorHasItsCode() {
        let codes: [(DCError.Code, String)] = [
            (.featureUnsupported, "feature_unsupported"), (.invalidInput, "invalid_input"), (.invalidKey, "invalid_key"),
            (.serverUnavailable, "server_unavailable"), (.unknownSystemFailure, "unknown_system_failure")
        ]
        for (dc, reason) in codes {
            #expect(code(AttestFailure.error(.assert, from: DCError(dc), text: "x")) == "attest.assert.\(reason)")
        }
        #expect(code(AttestFailure.error(.key, from: CancellationError(), text: "x")) == "attest.key.other")
    }

    @Test func aKeychainFailureCarriesItsStatus() {
        let attester = PhoneAttester(items: RefusingKeychain(), service: "attest", attest: FakeAttestService())
        do throws(PlatformError) {
            _ = try attester.keyID()
            Issue.record("a key not kept")
        } catch {
            #expect(code(error) == "attest.key.keychain_\(errSecInteractionNotAllowed)")
        }
    }

    @Test func noAppAttestHereHasItsCode() {
        let attester = PhoneAttester(items: FakeKeychain(), service: "attest", attest: FakeAttestService(supported: false))
        do throws(PlatformError) {
            _ = try attester.keyID()
            Issue.record("a key without App Attest")
        } catch {
            #expect(code(error) == "attest.key.unsupported")
        }
    }

    /// A key DeviceCheck no longer knows is dropped, so the next key id is a fresh key.
    @Test func anInvalidKeyIsForgotten() throws {
        let keychain = FakeKeychain()
        let service = FakeAttestService()
        let attester = PhoneAttester(items: keychain, service: "attest", attest: service)
        _ = keychain.add(service: "attest", account: PhoneAttester.slot, value: Data("kept".utf8))
        service.failure.withLock { $0 = AttestFailure.error(.assert, from: DCError(.invalidKey), text: "no") }
        #expect(throws: PlatformError.self) { try attester.assert("kept", challenge: "c1") }
        #expect(try attester.keyID() == "new-key")
        _ = keychain.add(service: "attest", account: PhoneAttester.slot, value: Data("kept".utf8))
        service.failure.withLock { $0 = AttestFailure.error(.attest, from: DCError(.invalidKey), text: "no") }
        #expect(throws: PlatformError.self) { try attester.attest("new-key", challenge: "c1") }
        #expect(service.generated.withLock { $0 } == 1)
        #expect(try attester.keyID() == "new-key")
        #expect(service.generated.withLock { $0 } == 2)
    }

    /// Any other failure keeps the key.
    @Test func anotherFailureKeepsTheKey() throws {
        let keychain = FakeKeychain()
        let service = FakeAttestService()
        let attester = PhoneAttester(items: keychain, service: "attest", attest: service)
        _ = keychain.add(service: "attest", account: PhoneAttester.slot, value: Data("kept".utf8))
        service.failure.withLock { $0 = AttestFailure.error(.assert, from: DCError(.serverUnavailable), text: "no") }
        #expect(throws: PlatformError.self) { try attester.assert("kept", challenge: "c1") }
        #expect(try attester.keyID() == "kept")
    }

    @Test func aForgottenKeyIsMadeAgain() throws {
        let service = FakeAttestService()
        let attester = PhoneAttester(items: FakeKeychain(), service: "attest", attest: service)
        _ = try attester.keyID()
        attester.forgetKey()
        _ = try attester.keyID()
        #expect(service.generated.withLock { $0 } == 2)
    }
}

/// Notifications in memory: the requests added, and what was removed.
final class FakeNoticeCenter: NoticeCenter, @unchecked Sendable {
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
        case .refused: done(PlatformError(text: "refused"))
        case .never: break
        }
    }

    func removePending(_ identifiers: [String]) { lock.withLock { removedPending += identifiers } }

    func removeDelivered(_ identifiers: [String]) { lock.withLock { removedDelivered += identifiers } }
}

/// How often the owner was asked to let Outwright notify.
final class PermissionAsked: Sendable {
    let times = Mutex(0)
}

@Suite struct PhoneNotifierTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func notifier(
        _ center: FakeNoticeCenter, quiet: DoNotDisturb = DoNotDisturb(), asked: PermissionAsked = PermissionAsked()
    ) -> PhoneNotifier {
        let now = now
        return PhoneNotifier(
            center: center, askOnce: { asked.times.withLock { $0 += 1 } }, doNotDisturb: { quiet }, now: { now },
            answerWithin: .milliseconds(100))
    }

    @Test func aReminderIsScheduledForItsTime() throws {
        let center = FakeNoticeCenter()
        let asked = PermissionAsked()
        let info = #"{"event":"e1"}"#
        try notifier(center, asked: asked).schedule(
            "r1", atUnix: Int64(now.timeIntervalSince1970) + 600, title: "Lunch", body: "In 10 minutes", info: info)
        let request = try #require(center.added.first)
        #expect(request.identifier == "r1")
        #expect(request.content.title == "Lunch")
        #expect(request.content.userInfo["event"] as? String == "e1")
        #expect(request.content.sound != nil)
        #expect((request.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval == 600)
        #expect(asked.times.withLock { $0 } == 1)
    }

    @Test func aReminderWhoseTimeHasPassedIsNotShownLate() throws {
        let center = FakeNoticeCenter()
        try notifier(center).schedule(
            "r1", atUnix: Int64(now.timeIntervalSince1970) - 60, title: "Lunch", body: "", info: nil)
        #expect(center.added.isEmpty)
        #expect(center.removedPending == ["r1"])
    }

    @Test func underDoNotDisturbAReminderComesQuietly() throws {
        let center = FakeNoticeCenter()
        let quiet = DoNotDisturb(until: now.addingTimeInterval(3_600))
        try notifier(center, quiet: quiet).schedule(
            "r1", atUnix: Int64(now.timeIntervalSince1970) + 600, title: "Lunch", body: "", info: nil)
        let request = try #require(center.added.first)
        #expect(request.content.interruptionLevel == .passive)
        #expect(request.content.sound == nil)
    }

    @Test func aReminderAfterDoNotDisturbEndsIsHeard() throws {
        let center = FakeNoticeCenter()
        let quiet = DoNotDisturb(until: now.addingTimeInterval(300))
        try notifier(center, quiet: quiet).schedule(
            "r1", atUnix: Int64(now.timeIntervalSince1970) + 600, title: "Lunch", body: "", info: nil)
        #expect(center.added.first?.content.sound != nil)
    }

    @Test func noAnswerOrARefusalIsAnError() {
        let center = FakeNoticeCenter()
        center.answer = .never
        let fire = Int64(now.timeIntervalSince1970) + 600
        #expect(throws: PlatformError.self) {
            try notifier(center).schedule("r1", atUnix: fire, title: "", body: "", info: nil)
        }
        center.answer = .refused
        #expect(throws: PlatformError.self) {
            try notifier(center).schedule("r2", atUnix: fire, title: "", body: "", info: nil)
        }
        #expect(throws: PlatformError.self) {
            try notifier(center).schedule(nil, atUnix: fire, title: "", body: "", info: nil)
        }
    }

    @Test func aWithdrawnReminderGoesEverywhere() {
        let center = FakeNoticeCenter()
        notifier(center).withdraw("r1")
        notifier(center).withdraw(nil)
        #expect(center.removedPending == ["r1"])
        #expect(center.removedDelivered == ["r1"])
    }
}

@Suite struct BonjourNeighboursTests {
    @Test func onlyANameAndAPortAreAdvertised() {
        let neighbours = BonjourNeighbours()
        #expect(throws: PlatformError.self) { try neighbours.advertise(nil, port: 4_000) }
        #expect(throws: PlatformError.self) { try neighbours.advertise("phone", port: 0) }
        #expect(throws: PlatformError.self) { try neighbours.advertise("phone", port: 65_536) }
    }

    @Test func aServiceIsBrowsedForByItsTypeAlone() {
        #expect(BonjourNeighbours.browseType("_outwright-setup._tcp.") == "_outwright-setup._tcp")
        #expect(BonjourNeighbours.browseType("_outwright-setup._tcp") == "_outwright-setup._tcp")
        #expect(throws: PlatformError.self) { try BonjourNeighbours().browse(nil) { _, _, _ in } }
    }
}
