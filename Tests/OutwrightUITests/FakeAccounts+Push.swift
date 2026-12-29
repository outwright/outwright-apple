// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes

/// Push, as `push.status`, `push.token`, `push.enable`, `push.disable`, `push.included` and `push.renew`
/// answer it.
extension FakeAccounts {
    mutating func pushAnswer(_ request: CommandRequest) -> [JSONValue]? {
        let params = request.params
        switch request.command {
        case "push.status": return pushStatus(params["account"])
        case "push.token":
            guard pushOffered else { return [ScriptedEngine.error("push_not_offered")] }
            token = params["token"]
            // A switch on that waited for the token is carried out again, told as the others are.
            pendingPush += awaitingToken.map { ($0, true) }
            awaitingToken = []
            return result([:])
        case "push.enable": return pushSwitch(params["account"] ?? "", enabling: true, wait: params["wait"] != "no")
        case "push.disable": return pushSwitch(params["account"] ?? "", enabling: false, wait: params["wait"] != "no")
        case "push.included":
            guard pushOffered else { return [ScriptedEngine.error("push_not_offered")] }
            let changed = pushIncluded != request.params["included"]
            pushIncluded = request.params["included"]
            var answer: [String: JSONValue] = ["included": .bool(request.params["included"] == "yes")]
            if includedAnswersChanged { answer["changed"] = .bool(changed) }
            return result(answer)
        case "push.renew":
            guard pushOffered else { return [ScriptedEngine.error("push_not_offered")] }
            return result([:])
        default: return nil
        }
    }

    private func pushStatus(_ only: String?) -> [JSONValue] {
        let rows = list.filter { only == nil || $0.id == only }.map { found -> JSONValue in
            let state = push[found.id] ?? Push()
            return .object([
                "account": .string(found.id), "enabled": .bool(state.enabled),
                "guide": .string(state.guide), "address": .string(state.address),
                "address_active": .bool(state.addressActive), "address_dropped": .bool(state.addressDropped),
                "folders": .bool(state.enabled && state.folders)
            ])
        }
        return result(["offered": .bool(pushOffered), "accounts": .array(rows)])
    }

    private mutating func pushSwitch(_ id: String, enabling: Bool, wait: Bool) -> [JSONValue] {
        log.append("\(enabling ? "push.enable" : "push.disable") \(id)")
        guard pushOffered else { return [ScriptedEngine.error("push_not_offered")] }
        guard account(id) != nil else { return [ScriptedEngine.error("not_found")] }
        if !wait {
            // The wish is kept and answered at once; how it ends is told by the `push` broadcast.
            pendingPush.append((id, enabling))
            return result(["enabled": .bool(enabling)])
        }
        if let failure = pushOutcome(id, enabling: enabling).code { return [ScriptedEngine.error(failure)] }
        return result(["account": .string(id), "enabled": .bool(enabling)])
    }

    /// Carries out a switch: what the servers answer, as the code of its failure; nil for none.
    mutating func pushOutcome(_ id: String, enabling: Bool) -> (state: String, code: String?) {
        if enabling {
            if needsToken, token == nil {
                awaitingToken.insert(id)
                return ("failed", "no_device_token")
            }
            if let code = enableFails[id] { return ("failed", code) }
            // The servers are asked only here: none of the account's offers push.
            if !(push[id] ?? Push()).offered { return ("failed", "push_unsupported") }
        }
        push[id, default: Push()].enabled = enabling
        if !enabling, let code = disableFails[id] { return ("failed", code) }
        return (enabling ? "on" : "off", nil)
    }

    /// The switches kept to carry out behind their answers, which the engine takes.
    mutating func takePendingPush() -> [(String, Bool)] {
        defer { pendingPush = [] }
        return pendingPush
    }
}
