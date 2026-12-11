// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

@preconcurrency import Engine
import Foundation
import OutwrightClient

/// What the phone gives the Go engine: its keychain, notifications, locale, name, the sign-in sheet,
/// Bonjour for a direct setup move and App Attest, each through the interfaces of
/// engine/mobile/app. What each does is OutwrightClient's; these only speak gomobile's protocols.
enum EngineServices {
    /// The services the app and the notification extension share; the app adds its sign-in sheet
    /// (`browser`) and Bonjour, which the extension has neither of.
    static func make(browser: (any AppBrowserProtocol)? = nil, neighbours: Bool = false) -> AppServices? {
        guard let services = AppEmptyServices() else { return nil }
        services.secrets = KeychainSecrets()
        services.notifier = UserNotifier()
        services.locale = PhoneLocale()
        services.device = PhoneDevice()
        services.attester = EngineAttester()
        services.browser = browser
        if neighbours {
            services.neighbours = Neighbours()
        }
        return services
    }
}

/// The engine's secrets in the keychain (`PhoneSecrets`).
final class KeychainSecrets: NSObject, AppSecretsProtocol {
    private let secrets = PhoneSecrets()

    func get(_ key: String?) throws -> Data { try secrets.get(key) }

    func set(_ key: String?, value: Data?) throws { try secrets.set(key, value: value) }

    func add(_ key: String?, value: Data?) throws { try secrets.add(key, value: value) }

    func remove(_ key: String?) throws { try secrets.remove(key) }
}

/// Reminders as local notifications (`PhoneNotifier`).
final class UserNotifier: NSObject, AppNotifierProtocol {
    private let notifier = PhoneNotifier()

    func schedule(_ id: String?, atUnix: Int64, title: String?, body: String?, info: String?) throws {
        try notifier.schedule(id, atUnix: atUnix, title: title, body: body, info: info)
    }

    func withdraw(_ id: String?) throws { notifier.withdraw(id) }
}

final class PhoneLocale: NSObject, AppLocaleProtocol {
    func identifier() -> String {
        Locale.current.identifier(.bcp47)
    }
}

/// The phone's name as a setup carries it (`DeviceName`).
final class PhoneDevice: NSObject, AppDeviceProtocol {
    func name() -> String { DeviceName.current() }
}

/// The direct setup move's discovery (`BonjourNeighbours`).
final class Neighbours: NSObject, AppNeighboursProtocol {
    private let neighbours = BonjourNeighbours()

    func advertise(_ name: String?, port: Int64) throws { try neighbours.advertise(name, port: port) }

    func stopAdvertising(_ name: String?) { neighbours.stopAdvertising(name) }

    func browse(_ service: String?, sink: (any AppNeighbourSinkProtocol)?) throws {
        guard let sink else { throw PlatformError(text: "no service") }
        let found = FoundSink(sink: sink)
        try neighbours.browse(service) { name, host, port in found.sink.found(name, host: host, port: port) }
    }

    func stopBrowsing(_ service: String?) { neighbours.stopBrowsing(service) }
}

/// gomobile's sink proxy, which may be called from any thread.
private struct FoundSink: @unchecked Sendable {
    let sink: any AppNeighbourSinkProtocol
}

/// App Attest for the push relay (`PhoneAttester`), under the build's service.
final class EngineAttester: NSObject, AppAttesterProtocol {
    private let attester = PhoneAttester(service: BuildSettings.main.attestService)

    func keyID(_ failure: NSErrorPointer) -> String {
        do throws(PlatformError) {
            return try attester.keyID()
        } catch {
            failure?.pointee = error as NSError
            return ""
        }
    }

    func attest(_ keyID: String?, challenge: String?) throws -> Data {
        try attester.attest(keyID, challenge: challenge)
    }

    func assert(_ keyID: String?, challenge: String?) throws -> Data {
        try attester.assert(keyID, challenge: challenge)
    }

    func forgetKey() {
        attester.forgetKey()
    }
}
