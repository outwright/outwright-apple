// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import GRDB

/// A row of a store the Swift engine left, read without trusting its types: SQLite keeps whatever
/// a column was given, so a value of the wrong type (or a column missing) reads as nil, never a
/// trap. GRDB's typed subscripts end the app on such a value, at every start.
extension Row {
    /// The column's value as SQLite holds it: Int64, Double, String, Data, or nil.
    private func stored(_ column: String) -> (any DatabaseValueConvertible)? {
        let value: (any DatabaseValueConvertible)? = self[column]
        return value
    }

    /// The column's text; nil for NULL, a missing column or another type.
    public func oldText(_ column: String) -> String? {
        stored(column) as? String
    }

    /// The column's whole number; nil for NULL, a missing column, another type or one past `Int`.
    public func oldInteger(_ column: String) -> Int? {
        guard let value = stored(column) as? Int64 else { return nil }
        return Int(exactly: value)
    }

    /// The column as a flag: a whole number not 0.
    public func oldFlag(_ column: String) -> Bool? {
        guard let value = stored(column) as? Int64 else { return nil }
        return value != 0
    }

    /// The column's bytes: a blob, or text as UTF-8; nil for anything else.
    public func oldData(_ column: String) -> Data? {
        switch stored(column) {
        case let data as Data: data
        case let text as String: Data(text.utf8)
        default: nil
        }
    }
}
