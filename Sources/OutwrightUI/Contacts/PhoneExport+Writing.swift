// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// The writing of an account's contacts to the phone, away from the main actor.
extension PhoneExport {
    /// Writes the contacts a change named into the account's group `group`; false, with nothing
    /// written, when that group is no longer on the phone (the whole account is written then).
    nonisolated static func savePart(
        _ named: NamedContacts, exported: [String: String], group recorded: String, on side: PhoneSide
    ) throws(PhoneContactsError) -> Bool {
        let address = side.address
        let group = try side.phone.group(identifier: recorded, name: address)
        guard group.identifier == recorded else {
            // A group made now is the account's; one found by name is adopted by the whole export.
            if !group.adopted { side.records.setGroup(group.identifier, address) }
            return false
        }
        let inGroup = Set(try side.phone.members(ofGroup: group.identifier).map(\.identifier))
        let writes = PhoneExportWrites(
            upsert: named.wanted.map { ($0, exported[$0.id]) },
            remove: named.gone.compactMap { exported[$0] }.sorted())
        try write(writes, exported: exported, group: group.identifier, inGroup: inGroup, on: side)
        return true
    }

    nonisolated static func save(
        _ wanted: [PhoneContact], exported recorded: [String: String], recordedGroup: String?, on side: PhoneSide
    ) throws(PhoneContactsError) {
        let (address, phone, records) = (side.address, side.phone, side.records)
        var exported = recorded
        let group = try phone.group(identifier: recordedGroup, name: address)
        if group.identifier != recordedGroup {
            records.setGroup(group.identifier, address)
        }
        let members = try phone.members(ofGroup: group.identifier)
        if group.adopted {
            let adopted = PhoneExportPlan.adopt(
                members: members, wanted: wanted, exported: exported, taken: records.allIdentifiers())
            for (contact, identifier) in adopted {
                exported[contact] = identifier
                records.setExport(identifier, for: contact, address)
            }
        }
        try adoptHanded(members: members, wanted: wanted, exported: &exported, on: side)
        let plan = PhoneExportPlan.plan(exported: exported, wanted: wanted)
        try write(
            plan, exported: exported, group: group.identifier, inGroup: Set(members.map(\.identifier)), on: side)
    }

    /// The phone contacts the Swift engine made for the account, once the engine has its contacts:
    /// each that is the copy of a contact not exported yet (same name and first address) is
    /// adopted, and the others, copies of nothing now, are removed. While the engine has none of
    /// the account's contacts yet (its first sync after the upgrade), they wait.
    private nonisolated static func adoptHanded(
        members: [PhoneMember], wanted: [PhoneContact], exported: inout [String: String], on side: PhoneSide
    ) throws(PhoneContactsError) {
        let (address, phone, records) = (side.address, side.phone, side.records)
        let handed = records.handed(address)
        guard !handed.isEmpty, !wanted.isEmpty else { return }
        let mine = Set(handed)
        let adopted = PhoneExportPlan.adopt(
            members: members.filter { mine.contains($0.identifier) }, wanted: wanted, exported: exported,
            taken: records.allIdentifiers())
        for (contact, identifier) in adopted {
            exported[contact] = identifier
            records.setExport(identifier, for: contact, address)
        }
        let kept = Set(adopted.values)
        let gone = handed.filter { !kept.contains($0) }
        if !gone.isEmpty { try phone.remove(identifiers: gone, group: nil) }
        records.clearHanded(address)
    }

    /// Saves the writes' `upsert` into the group and removes the phone contacts in their `remove`,
    /// keeping the records in step; a contact that fails is tried again next time, the first
    /// failure thrown at the end.
    private nonisolated static func write(
        _ writes: PhoneExportWrites, exported: [String: String], group: String, inGroup: Set<String>,
        on side: PhoneSide
    ) throws(PhoneContactsError) {
        let (address, phone, records) = (side.address, side.phone, side.records)
        var failure: PhoneContactsError?
        for (contact, identifier) in writes.upsert {
            do throws(PhoneContactsError) {
                let saved = try phone.upsert(
                    contact, identifier: identifier, group: group,
                    addToGroup: identifier.map { !inGroup.contains($0) } ?? true)
                if saved != identifier {
                    records.setExport(saved, for: contact.id, address)
                }
            } catch {
                guard error != .denied else { throw error }
                failure = failure ?? error
            }
        }
        if !writes.remove.isEmpty {
            try phone.remove(identifiers: writes.remove, group: nil)
            let gone = Set(writes.remove)
            for (contact, identifier) in exported where gone.contains(identifier) {
                records.setExport(nil, for: contact, address)
            }
        }
        if let failure {
            throw failure
        }
    }
}
