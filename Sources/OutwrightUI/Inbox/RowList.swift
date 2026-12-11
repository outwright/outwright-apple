// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// A list's rows as the engine gave them, newest first (by date, then id), one per thread, found by
/// id and by thread without a pass over the list: a row taken out or put in costs a search by halves.
struct RowList {
    private(set) var rows: [MailRow] = []
    private var byID: [String: MailRow] = [:]
    /// The id of each thread's row.
    private var byThread: [String: String] = [:]

    init(_ rows: [MailRow] = []) {
        replace(with: rows)
    }

    var isEmpty: Bool { rows.isEmpty }
    var count: Int { rows.count }
    /// The oldest row.
    var last: MailRow? { rows.last }

    func row(_ id: String) -> MailRow? { byID[id] }

    /// The row of the thread.
    func row(thread: String) -> MailRow? { byThread[thread].flatMap { byID[$0] } }

    /// Every row, in order, from these; a thread given twice keeps its newest.
    mutating func replace(with given: [MailRow]) {
        rows = []
        byID = [:]
        byThread = [:]
        for row in given.sorted(by: DayGrouping.before) where byThread[row.thread] == nil && byID[row.id] == nil {
            rows.append(row)
            byID[row.id] = row
            byThread[row.thread] = row.id
        }
    }

    /// Takes the row out; the row taken, nil when there was none.
    @discardableResult
    mutating func remove(_ id: String) -> MailRow? {
        guard let row = byID.removeValue(forKey: id) else { return nil }
        if byThread[row.thread] == id { byThread[row.thread] = nil }
        let index = position(of: row)
        if index < rows.endIndex, rows[index].id == id {
            rows.remove(at: index)
        } else {
            rows.removeAll { $0.id == id }
        }
        return row
    }

    /// Puts the row in its place, in place of the row of its id or its thread; the rows it replaced.
    @discardableResult
    mutating func insert(_ row: MailRow) -> [MailRow] {
        var replaced: [MailRow] = []
        if let old = remove(row.id) { replaced.append(old) }
        if let other = byThread[row.thread], let old = remove(other) { replaced.append(old) }
        rows.insert(row, at: position(of: row))
        byID[row.id] = row
        byThread[row.thread] = row.id
        return replaced
    }

    /// Where the row stands, or would: the first row it comes before, found by halves.
    private func position(of row: MailRow) -> Int {
        var low = rows.startIndex
        var high = rows.endIndex
        while low < high {
            let middle = low + (high - low) / 2
            let after = DayGrouping.before(row, rows[middle]) || rows[middle].id == row.id
            if after { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
