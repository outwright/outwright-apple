// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

@preconcurrency import Engine
import Foundation
import OutwrightClient

/// What the phone gives the Go engine: its keychain, notifications, locale, name, the sign-in sheet,
/// Bonjour for a direct setup move, its backups and the security chip where the build gives one,
/// each through the interfaces of engine/mobile/app.
/// What each does is OutwrightClient's; these only speak gomobile's protocols.
enum EngineServices {
    /// The services the app and the notification extension share; the app adds its sign-in sheet
    /// (`browser`) and Bonjour, which the extension has neither of. `chip` is the security chip the
    /// build's composition gives and `deviceKey` the device's own key in it, none in the open build.
    static func make(
        browser: (any AppBrowserProtocol)? = nil, neighbours: Bool = false, chip: (any DeviceChip)? = nil,
        deviceKey: (any DeviceKey)? = nil
    ) -> AppServices? {
        guard let services = AppEmptyServices() else { return nil }
        services.secrets = KeychainSecrets()
        services.notifier = UserNotifier()
        services.locale = PhoneLocale()
        services.device = PhoneDevice()
        services.browser = browser
        services.enclave = chip.map(EngineEnclave.init)
        services.deviceKey = deviceKey.map(EngineDeviceKey.init)
        services.backups = EngineBackups()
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

    // A non-optional answer with an error pointer is not bridged as throws in an Objective-C
    // protocol: the error goes in the pointer, as the engine's binding asks.
    func keys(_ error: NSErrorPointer) -> String {
        do {
            return try secrets.keys().joined(separator: "\n")
        } catch let failure {
            error?.pointee = failure as NSError
            return ""
        }
    }
}

/// The security chip the build gives (`DeviceChip`), as the engine's secret store seals with it.
final class EngineEnclave: NSObject, AppEnclaveProtocol {
    private let chip: any DeviceChip

    init(chip: any DeviceChip) {
        self.chip = chip
    }

    func seal(_ plain: Data?) throws -> Data { try chip.seal(plain ?? Data()) }

    func unseal(_ sealed: Data?) throws -> Data { try chip.unseal(sealed ?? Data()) }
}

/// The device's own key the build gives (`DeviceKey`), as the engine signs with it.
final class EngineDeviceKey: NSObject, AppDeviceKeyProtocol {
    private let key: any DeviceKey

    init(key: any DeviceKey) {
        self.key = key
    }

    func publicKey() throws -> Data { try key.publicKey() }

    func sign(_ message: Data?) throws -> Data { try key.sign(message ?? Data()) }

    func replace() throws { try key.replace() }
}

/// The engine's home kept out of the phone's backups (`PhoneBackups`).
final class EngineBackups: NSObject, AppBackupsProtocol {
    private let backups = PhoneBackups()

    func exclude(_ dir: String?) throws { try backups.exclude(dir) }
}

/// Reminders as local notifications (`PhoneNotifier`).
final class UserNotifier: NSObject, AppNotifierProtocol {
    private let notifier = PhoneNotifier(log: PhoneLog.at(appGroup: EngineBuild.value("OutwrightAppGroup")))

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
