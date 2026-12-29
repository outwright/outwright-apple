// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes

/// Adding an account: `accounts.discover`, `accounts.provider`, `accounts.add`, `accounts.signin` and
/// the sign-in offer dismissed.
extension FakeAccounts {
    /// Adding an account: the lookups, the add and the sign-ins.
    mutating func setupAnswer(_ request: CommandRequest, chosen: Bool) -> [JSONValue]? {
        let params = request.params
        switch request.command {
        case "accounts.discover": return discoverAnswer()
        case "accounts.provider": return providerAnswer(params)
        case "accounts.add": return add(params, chosen: chosen)
        case "accounts.signin": return signIn(params)
        case "accounts.dav_lookup": return result(["account": .string(params["account"] ?? "")])
        case "accounts.autoreplies": return autoRepliesAnswer(params["account"] ?? "")
        case "accounts.autoreplies.set": return setAutoReplies(params)
        default: return nil
        }
    }

    private func autoRepliesAnswer(_ account: String) -> [JSONValue] {
        var state = autoReplies[account] ?? ["path": .string("none")]
        state["account"] = .string(account)
        return result(state)
    }

    /// `accounts.autoreplies.set`: the setting kept, and the banner's item with it as the engine's
    /// store lays it over.
    private mutating func setAutoReplies(_ params: [String: String]) -> [JSONValue] {
        let account = params["account"] ?? ""
        var state = autoReplies[account] ?? ["path": .string("none")]
        let enabled = params["enabled"] == "yes"
        state["enabled"] = .bool(enabled)
        state["message"] = .string(params["message"] ?? "")
        state["externalMessage"] = .string(params["external_message"] ?? "")
        state["audience"] = params["audience"].map(JSONValue.string) ?? .null
        state["start"] = params["start"].map(JSONValue.string) ?? .null
        state["end"] = params["end"].map(JSONValue.string) ?? .null
        autoReplies[account] = state
        extraAttention[account, default: []].removeAll { $0["id"]?.string == "autoreplies.on" }
        if enabled { extraAttention[account, default: []].append(.object(["id": .string("autoreplies.on")])) }
        return autoRepliesAnswer(account)
    }

    private func discoverAnswer() -> [JSONValue] {
        let server = { (host: String, port: Int) in
            JSONValue.object(["host": .string(host), "port": .number(Double(port)), "security": .string("tls")])
        }
        var found: [String: JSONValue] = [
            "imap": server(discovered.imap, 993), "smtp": server(discovered.smtp, 465),
            "guessed": .bool(discovered.guessed)
        ]
        if let calDAV = discoveredDAV.calDAV { found["caldav"] = .string(calDAV) }
        if let cardDAV = discoveredDAV.cardDAV { found["carddav"] = .string(cardDAV) }
        if !discoveredOutside.isEmpty { found["outside"] = .array(discoveredOutside.map(JSONValue.string)) }
        found["provider"] = .string(discoveredProvider ?? "standard")
        if discoveredOAuth { found["oauth"] = .bool(true) }
        return result(found)
    }

    private func providerAnswer(_ params: [String: String]) -> [JSONValue] {
        let domain = (params["email"] ?? "").split(separator: "@").last.map(String.init)?.lowercased() ?? ""
        let provider = providers[domain] ?? "standard"
        return result([
            "provider": .string(provider),
            "oauth": .bool(provider != "standard" && !passwordProviders.contains(provider))
        ])
    }

    /// `accounts.add`: servers it finds outside the domain are the owner's choice first; then the
    /// password must be the servers' one.
    private mutating func add(_ params: [String: String], chosen: Bool) -> [JSONValue] {
        let email = params["email"] ?? ""
        if params["imap"] == nil, !outsideHosts.isEmpty, !chosen {
            return [
                ScriptedEngine.error(
                    "owner_choice", "Send the password to these servers?",
                    payload: .object(["hosts": .array(outsideHosts.map(JSONValue.string))]))
            ]
        }
        guard params["password"] == password else { return [ScriptedEngine.error("sign_in_needed")] }
        let id = UUID().uuidString.lowercased()
        added(id, email)
        change(id) { found in
            if let name = params["sender_name"], !name.isEmpty { found.senderName = name }
            if let user = params["user"], !user.isEmpty { found.user = user }
            found.calDAV = params["caldav"] ?? ""
            found.cardDAV = params["carddav"] ?? ""
        }
        return result(["account": account(id).map(Self.row) ?? .null])
    }

    /// `accounts.signin`: the provider's account, added, or the one of that address signed in again.
    private mutating func signIn(_ params: [String: String]) -> [JSONValue] {
        let email = params["email"] ?? ""
        if let found = list.first(where: { $0.address.lowercased() == email.lowercased() }) {
            // A password account signed in is switched to OAuth.
            change(found.id) {
                $0.state = "synced"
                $0.auth = "oauth"
            }
            return result(["account": account(found.id).map(Self.row) ?? .null])
        }
        let id = UUID().uuidString.lowercased()
        added(id, email.isEmpty ? "someone@example.org" : email)
        change(id) { found in
            found.provider = params["provider"] ?? "standard"
            found.auth = "oauth"
        }
        return result(["account": account(id).map(Self.row) ?? .null])
    }
}
