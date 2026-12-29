// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// The address's domain, the hosts the password goes to, and the engine's answers, read without
/// the form.
extension AddAccountModel {
    /// The lower-case domain of `address`, when it has one.
    public static func domain(of address: String) -> String? {
        guard let atSign = address.lastIndex(of: "@") else { return nil }
        let domain = address[address.index(after: atSign)...].trimmingCharacters(in: .whitespaces).lowercased()
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".") ? domain : nil
    }

    static func sameHost(_ first: String, _ second: String) -> Bool {
        trimmedHost(first) == trimmedHost(second)
    }

    static func trimmedHost(_ host: String) -> String {
        host.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
    }

    /// The host of a found address, while the field still names that host.
    static func sameHostOf(_ found: String?, _ field: String) -> String? {
        guard let found, let foundHost = URL(string: found)?.host(),
            let currentHost = URL(string: field.trimmingCharacters(in: .whitespaces))?.host(),
            sameHost(foundHost, currentHost)
        else { return nil }
        return trimmedHost(foundHost)
    }

    /// Both servers have a host and a port.
    static func serversFilled(_ imap: EngineServer?, _ smtp: EngineServer?) -> Bool {
        guard let imap, let smtp else { return false }
        return !imap.host.isEmpty && !smtp.host.isEmpty && imap.port > 0 && smtp.port > 0
    }

    /// Whether the server is the one the lookup found, as found.
    static func isFound(_ server: EngineServer, _ found: EngineServer?) -> Bool {
        guard let found else { return false }
        return sameHost(server.host, found.host) && server.port == found.port && server.security == found.security
    }

    /// On unless switched off, or a found address was blanked; on and blank with nothing found
    /// stays on, for the engine to look for one.
    static func isOn(_ switchedOn: Bool, _ field: String, _ found: String?) -> Bool {
        switchedOn && !(trimmed(field) == nil && found != nil)
    }

    static func trimmed(_ text: String) -> String? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? nil : typed
    }

    /// Why the engine did not add it, by its code.
    static func addError(_ error: ClientError) -> AddAccountError {
        guard case .engine(let code, _, _) = error else { return .notAdded }
        switch code {
        case "sign_in_needed": return .refused
        case "server_failed": return .unreachable
        default: return .notAdded
        }
    }
}
