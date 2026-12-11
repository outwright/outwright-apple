// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// What a setup file carries once opened: named parts, each the JSON of one piece of the setup.
struct SetupBundle: Codable, Sendable, Equatable {
    struct Part: Codable, Sendable, Equatable {
        var version: Int
        /// The part's name for the owner, in the language of the device that wrote it: shown by a
        /// reader that does not know the part. Hostile: read through `SetupBundle.label(of:)`.
        var title: String?
        /// The part's own JSON.
        var content: Data

        init(version: Int, title: String? = nil, content: Data) {
            self.version = version
            self.title = title
            self.content = content
        }
    }

    static let currentVersion = 1
    static let maxParts = 64
    static let maxPartSize = 8 * 1024 * 1024

    var version: Int
    var created: Date
    var device: String
    var parts: [String: Part]

    init(version: Int = SetupBundle.currentVersion, created: Date, device: String, parts: [String: Part]) {
        self.version = version
        self.created = created
        self.device = device
        self.parts = parts
    }
}

extension SetupBundle {
    func sealed(passphrase: Passphrase, parameters: Argon2Parameters = .writer) throws(SetupError) -> Data {
        let sealed = try SymmetricMessage.seal(
            [UInt8](try encoded()), passphrase: [UInt8](passphrase.display.utf8), parameters: parameters)
        return Data(sealed)
    }

    static func opened(_ file: Data, passphrase: Passphrase) throws(SetupError) -> SetupBundle {
        guard file.count <= SymmetricMessage.maximumSize else { throw .tooLarge }
        let plain = try SymmetricMessage.open([UInt8](file), passphrase: [UInt8](passphrase.display.utf8))
        return try decoded(Data(plain))
    }

    /// The bundle's JSON, as a setup file or the direct transfer carries it.
    func encoded() throws(SetupError) -> Data {
        guard parts.count <= Self.maxParts, parts.values.allSatisfy({ $0.content.count <= Self.maxPartSize }) else {
            throw .tooLarge
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Whole seconds, in UTC.
        encoder.dateEncodingStrategy = .iso8601
        do { return try encoder.encode(self) } catch { throw .malformed }
    }

    /// A bundle from its JSON, which is hostile: the version and the caps are checked.
    static func decoded(_ json: Data) throws(SetupError) -> SetupBundle {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom(Self.date)
        let bundle: SetupBundle
        do { bundle = try decoder.decode(SetupBundle.self, from: json) } catch { throw .malformed }
        guard bundle.version >= 1 else { throw .malformed }
        guard bundle.version <= currentVersion else { throw .unsupported }
        guard bundle.parts.count <= maxParts, bundle.parts.values.allSatisfy({ $0.content.count <= maxPartSize }) else {
            throw .tooLarge
        }
        return bundle
    }

    /// An RFC 3339 date, with or without fractional seconds (another writer may keep them).
    private static func date(_ decoder: any Decoder) throws -> Date {
        let text = try decoder.singleValueContainer().decode(String.self)
        let whole = Date.ISO8601FormatStyle()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        guard text.utf8.count <= 64,
            let date = (try? whole.parse(text)) ?? (try? fractional.parse(text))
        else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "date"))
        }
        return date
    }
}
