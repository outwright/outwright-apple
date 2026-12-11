// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// What a build was made with: values its spec set as build settings, carried into Info.plist
/// and read at launch (the engine gets its own share through `EngineBuild`). The open build sets
/// none of them; whatever is missing is simply not there (no relay, no push). A provider reads its
/// own values with `value(_:)`. Read by the app and its extension.
public struct BuildSettings: Sendable, Equatable {
    /// The push relay; https only.
    public var relay: URL?
    /// The app group the app and its notification extension share.
    public var appGroup: String?
    /// The test hooks' class names; only the end-to-end build names any.
    public var launchHooks: [String]
    /// The keychain service the App Attest key's id is kept under (`OutwrightAttestService`): the
    /// build's own, so a build keeps the key its relay knows; one of the app's own when unset.
    public var attestService: String
    /// The App Attest key's service in a build that sets none.
    static let ownAttestService = "app.outwright.engine.attest"

    /// Every Outwright value the build set, by Info.plist key.
    private let values: [String: String]

    static let maxLength = 512

    public init(info: [String: Any]) {
        var values: [String: String] = [:]
        for key in info.keys where key.hasPrefix("Outwright") {
            values[key] = Self.value(key, info: info)
        }
        self.values = values
        func text(_ key: String) -> String? { values[key] }
        relay = text("OutwrightRelay").flatMap(URL.init(string:))
            .flatMap { $0.scheme == "https" && $0.host != nil ? $0 : nil }
        appGroup = text("OutwrightAppGroup")
        attestService = text("OutwrightAttestService") ?? Self.ownAttestService
        launchHooks = (text("OutwrightLaunchHooks") ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// A value the build set (an Info.plist key starting with `Outwright`); nil when empty or unset.
    public func value(_ key: String) -> String? {
        values[key]
    }

    /// The running app's or extension's own.
    public static var main: BuildSettings {
        BuildSettings(info: Bundle.main.infoDictionary ?? [:])
    }

    /// The build's value of an Info.plist key in `info`, trimmed; nil when unset (an unset build
    /// setting reaches Info.plist as nothing, or as its own `$(NAME)`) or too long to be one. Every
    /// reader of the build's values reads them through this.
    static func value(_ key: String, info: [String: Any]) -> String? {
        guard let text = (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty, !text.hasPrefix("$("), text.utf8.count <= maxLength
        else { return nil }
        return text
    }
}
