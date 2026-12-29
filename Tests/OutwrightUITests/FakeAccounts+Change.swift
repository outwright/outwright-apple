// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes

/// Changing an account: `accounts.set` and `accounts.dav_confirm`.
extension FakeAccounts {
    /// `accounts.set`: the names, the password (it must be the account's) and the DAV addresses given,
    /// all or none (a typed address replaces one waiting; blank where one was turns the side off). A
    /// blank address whose side has unsent changes is the owner's choice first.
    mutating func set(_ params: [String: String], chosen: Bool) -> [JSONValue] {
        guard let id = params["account"], let found = account(id) else { return [ScriptedEngine.error("not_found")] }
        if params["password"] != nil, params["password"] != password {
            return [ScriptedEngine.error("sign_in_needed")]
        }
        if Self.davInvalid(params) { return [ScriptedEngine.error("invalid_input")] }
        let report = unsentLost(params, found)
        if !report.isEmpty, !chosen {
            return [ScriptedEngine.error("owner_choice", "Change the account?", payload: .object(report))]
        }
        apply(params, to: id)
        return result(["account": account(id).map(Self.details) ?? .null])
    }

    /// A DAV address given that is not https.
    private static func davInvalid(_ params: [String: String]) -> Bool {
        ["caldav", "carddav"].contains { key in
            guard let url = params[key] else { return false }
            return !url.isEmpty && !url.hasPrefix("https://")
        }
    }

    /// The unsent changes a blanked address would lose, as `owner_choice` reports them.
    private func unsentLost(_ params: [String: String], _ found: Account) -> [String: JSONValue] {
        var report: [String: JSONValue] = [:]
        let lost = unsent[found.id] ?? (0, 0)
        if params["caldav"] == "", !found.calDAV.isEmpty, lost.events > 0 {
            report["unsent_calendars"] = .number(Double(lost.events))
        }
        if params["carddav"] == "", !found.cardDAV.isEmpty, lost.contacts > 0 {
            report["unsent_contacts"] = .number(Double(lost.contacts))
        }
        return report
    }

    /// The names, the DAV addresses and Use JMAP given, kept; a password given to an account of the
    /// owner's own server that signs in on its page makes it a password account again.
    private mutating func apply(_ params: [String: String], to id: String) {
        if params["password"] != nil { change(id) { if $0.provider == "standard" { $0.auth = "password" } } }
        if let name = params["name"] { change(id) { $0.name = name.isEmpty ? $0.address : name } }
        if let name = params["sender_name"] { change(id) { $0.senderName = name } }
        if let initials = params["initials"] { change(id) { $0.initials = initials } }
        if let url = params["caldav"] { davSet(id, true, url) }
        if let url = params["carddav"] { davSet(id, false, url) }
        if let use = params["use_jmap"] { change(id) { $0.useJMAP = use == "yes" } }
    }

    private mutating func davSet(_ id: String, _ calendars: Bool, _ url: String) {
        change(id) { found in
            if calendars {
                let had = !found.calDAV.isEmpty || !found.calDAVWaiting.isEmpty || found.calDAVOff
                found.calDAV = url
                found.calDAVWaiting = ""
                found.calDAVOff = url.isEmpty && had
            } else {
                let had = !found.cardDAV.isEmpty || !found.cardDAVWaiting.isEmpty || found.cardDAVOff
                found.cardDAV = url
                found.cardDAVWaiting = ""
                found.cardDAVOff = url.isEmpty && had
            }
        }
    }

    /// `accounts.dav_confirm`: a yes uses the waiting address, a no drops it (off when none is left).
    mutating func davConfirm(_ params: [String: String]) -> [JSONValue] {
        guard let id = params["account"], account(id) != nil else { return [ScriptedEngine.error("not_found")] }
        let yes = params["yes"] == "yes" || params["yes"] == "true"
        change(id) { found in
            if params["kind"] == "calendars" {
                if yes { found.calDAV = found.calDAVWaiting } else { found.calDAVOff = found.calDAV.isEmpty }
                found.calDAVWaiting = ""
            } else {
                if yes { found.cardDAV = found.cardDAVWaiting } else { found.cardDAVOff = found.cardDAV.isEmpty }
                found.cardDAVWaiting = ""
            }
        }
        return result(["account": account(id).map(Self.details) ?? .null])
    }
}
