// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import OutwrightClient

/// The kind of device the app runs on, which names it in the interface's text: "this phone",
/// "this iPad", "this Mac".
public enum DeviceKind: Sendable, Equatable, CaseIterable {
    case phone
    case pad
    case mac

    /// This device's kind, read from its model identifier, so it is safe from any thread.
    public static let current: DeviceKind = {
        #if os(macOS)
        .mac
        #else
        DeviceName.current() == "iPad" ? .pad : .phone
        #endif
    }()

    /// The device's name in text: nil for the phone, whose text is written that way.
    private var name: String? {
        switch self {
        case .phone: nil
        case .pad: "iPad"
        case .mac: "Mac"
        }
    }

    /// The text, written for the phone ("this phone", "the phone", "your phone", "iPhone"), as it names this kind of
    /// device. Each such text has its variants in the String Catalog under the names this gives.
    public func naming(_ phoneText: String) -> String {
        guard let name else { return phoneText }
        return phoneText
            .replacingOccurrences(of: "this phone", with: "this \(name)")
            .replacingOccurrences(of: "the phone", with: "the \(name)")
            .replacingOccurrences(of: "The phone", with: "The \(name)")
            .replacingOccurrences(of: "your phone", with: "your \(name)")
            .replacingOccurrences(of: "iPhone", with: name)
    }

    /// The text that names the phone, as this device's kind names it.
    public static func naming(_ phoneText: String) -> String { current.naming(phoneText) }

    /// Each text in the bundle's String Catalog that names the phone and has no variant for one
    /// of `kinds` in one of its languages, as "language: variant". Empty when every one has them.
    public static func missingVariants(in bundle: Bundle, for kinds: [DeviceKind] = [.pad, .mac]) -> [String] {
        let languages = bundle.localizations.filter { $0 != "Base" }.sorted()
        guard let english = table(in: bundle, language: "en") else { return ["en: no Localizable.strings"] }
        let phoneTexts = english.keys.filter(namesThePhone).sorted()
        var missing: [String] = []
        for language in languages {
            let strings = table(in: bundle, language: language) ?? [:]
            for text in phoneTexts {
                for kind in kinds {
                    let variant = kind.naming(text)
                    if strings[variant] == nil { missing.append("\(language): \(variant)") }
                }
            }
        }
        return missing
    }

    /// Whether a text names the phone as the device it shows on.
    static func namesThePhone(_ text: String) -> Bool {
        ["this phone", "the phone", "The phone", "your phone", "iPhone"].contains { text.contains($0) }
    }

    private static func table(in bundle: Bundle, language: String) -> [String: String]? {
        guard let url = bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil,
                                   localization: language),
            let dictionary = NSDictionary(contentsOf: url) as? [String: String]
        else { return nil }
        return dictionary
    }
}
