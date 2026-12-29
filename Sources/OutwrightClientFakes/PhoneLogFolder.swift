// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient

/// A phone log in a folder of a test's own, and the lines written to it, read back as records.
public struct PhoneLogFolder: Sendable {
    public let home: URL
    public let log: PhoneLog

    /// A fresh folder; `remove` it when done.
    public init(limit: Int = PhoneLog.standardLimit) {
        home = FileManager.default.temporaryDirectory.appending(path: "phone-log-\(UUID().uuidString)")
        log = PhoneLog(home: home, limit: limit)
    }

    /// The lines of `name` (the log, or the one turned over), each read as a record; a line that
    /// is no record reads as nil.
    public func entries(_ name: String = PhoneLog.fileName) -> [PhoneLogEntry?] {
        guard let data = try? Data(contentsOf: home.appending(path: name)) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).map { try? JSONDecoder().decode(PhoneLogEntry.self, from: $0) }
    }

    /// The places of the log's lines, in order.
    public var places: [String] { entries().map { $0?.place ?? "" } }

    public func remove() {
        try? FileManager.default.removeItem(at: home)
    }
}
