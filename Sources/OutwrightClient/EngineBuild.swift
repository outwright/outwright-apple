// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// The build's values the app hands the engine at its start (engine/mobile/app's Build), read from
/// the app's Info.plist keys: one source of truth for both sides.
public enum EngineBuild {
    /// Each Info.plist key and the engine's key for it.
    static let keys: [(info: String, engine: String)] = [
        ("OutwrightMicrosoft", "microsoft"), ("OutwrightMicrosoftClientID", "microsoft_client_id"),
        ("OutwrightMicrosoftRedirect", "microsoft_redirect"), ("OutwrightOpenPGP", "openpgp"),
        ("OutwrightSMIME", "smime"), ("OutwrightPlus", "plus"),
        ("OutwrightPlusFeatures", "plus_features"), ("OutwrightRelay", "relay"),
        ("OutwrightAPNsEnvironment", "apns_environment"), ("OutwrightAppGroup", "app_group"),
        ("OutwrightOAuthClientDocument", "oauth_client_document"),
        // The plan the build is: the engine refuses to start when it was composed for another.
        ("OutwrightPlan", "plan"), (versionKey, "version")
    ]

    /// The JSON the engine reads, from `value` (the build's value of an Info.plist key, nil when
    /// unset); a value left unset is left out.
    public static func values(_ value: (String) -> String?) -> Data {
        var out: [String: String] = [:]
        for key in keys {
            if let text = value(key.info), !text.isEmpty { out[key.engine] = text }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(out)) ?? Data("{}".utf8)
    }

    /// The JSON the engine reads, from an Info.plist's values (`info`), with the build's version
    /// (`version(info:)`), which the engine answers with as its own.
    public static func values(info: [String: Any]) -> Data {
        values { $0 == versionKey ? version(info: info) : value($0, info: info) }
    }

    /// The Info.plist key of the build's one version: version.txt's X.Y.Z on a release, with the
    /// commit added on a local build (the Makefile's OUTWRIGHT_VERSION).
    static let versionKey = "OutwrightVersion"

    /// The build's one version, which the app shows and hands the engine: `OutwrightVersion`, else
    /// (a build that does not set it) the bundle's own version.
    public static func version(info: [String: Any]) -> String {
        value(versionKey, info: info) ?? value("CFBundleShortVersionString", info: info) ?? ""
    }

    /// The running app's one version, as `version(info:)` reads it.
    public static var version: String {
        version(info: Bundle.main.infoDictionary ?? [:])
    }

    /// The running app's or extension's value of an Info.plist key, as `value(_:info:)` reads it.
    public static func value(_ key: String) -> String? {
        value(key, info: Bundle.main.infoDictionary ?? [:])
    }

    /// The build's value of an Info.plist key in `info`, as `BuildSettings` reads it.
    public static func value(_ key: String, info: [String: Any]) -> String? {
        BuildSettings.value(key, info: info)
    }
}
