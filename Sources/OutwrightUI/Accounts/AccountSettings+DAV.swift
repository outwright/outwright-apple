// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// What the account's Sync calendar or Sync contacts switch did.
enum DAVSwitchOutcome: Equatable {
    case done
    /// Off with changes not on the server yet: nothing changed, the owner is asked first.
    case asks(unsent: Int)
    case notSaved
}

extension SettingsModel {
    /// The account's calendar or contacts switch moved: off with unsent changes asks first, unless
    /// the owner already said yes; else it is turned, and that side synced at once when on.
    func switchDAV(_ kind: DAVKind, on isOn: Bool, for id: String, confirmed: Bool = false) async -> DAVSwitchOutcome {
        if !isOn, !confirmed {
            // Changes that cannot be counted may be lost: nothing is turned off until they can be.
            guard let count = await unsentChanges(kind, of: id) else { return .notSaved }
            if count > 0 { return .asks(unsent: count) }
        }
        do throws(AccountSettingsError) {
            try await setDAVOn(kind, isOn, for: id)
        } catch {
            return .notSaved
        }
        if isOn { await refreshDAV(kind, of: id) }
        return .done
    }

    /// The owner's yes (used from the next sync, which follows at once) or no to the address found
    /// outside the domain; false when it could not be kept.
    func answerFoundDAVAddress(_ kind: DAVKind, yes: Bool, for id: String) async -> Bool {
        do throws(AccountSettingsError) {
            try await answerDAVAddress(kind, yes: yes, for: id)
        } catch {
            return false
        }
        if yes { await refreshDAV(kind, of: id) }
        return true
    }
}
