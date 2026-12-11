// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
@testable import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// What agents may do in each account, as Settings shows and changes it: the daemon's rules for
/// an agent's send and delete, and the timed leave the owner gave in a confirm.
@MainActor @Suite struct AgentRulesTests {
    private func world() async throws -> (MailWorld, String) {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
        }
        return (world, anna)
    }

    @Test func eachAccountHasItsSendAndDeleteRule() async throws {
        let (world, anna) = try await world()
        let rules = try #require(await world.app.agentRules())
        #expect(rules.map(\.kind) == [.send, .delete])
        #expect(rules.allSatisfy { $0.account == anna && $0.value == "ask" && $0.until == nil })
        #expect(rules[0].choices.map(\.value) == ["ask", "always", "drafts", "never"])
        #expect(rules[1].choices.map(\.value) == ["ask", "always", "never"])
    }

    @Test func aChosenRuleIsSetAndReadBack() async throws {
        let (world, anna) = try await world()
        let delete = try #require(await world.app.agentRules()?.first { $0.kind == .delete })
        #expect(await world.app.setAgentRule(delete, to: "always"))
        #expect(await world.mail.accountsFake.settings["gate.\(anna).delete"]?.string == "always")
        #expect(await world.app.agentRules()?.first { $0.kind == .delete }?.value == "always")
    }

    @Test func aRunningLeaveShowsItsEndAndEndingItKeepsTheRule() async throws {
        let (world, anna) = try await world()
        await world.mail.changeAccounts { $0.gateUntil["gate.\(anna).send"] = "2026-11-25T14:32:00.123456789Z" }
        let send = try #require(await world.app.agentRules()?.first { $0.kind == .send })
        let until = try #require(send.until)
        #expect(abs(until.timeIntervalSince1970 - 1_795_617_120.123) < 0.01)
        #expect(await world.app.endAgentLeave(send))
        let after = try #require(await world.app.agentRules()?.first { $0.kind == .send })
        #expect(after.until == nil && after.value == "ask")
    }

    @Test func endingALeaveKeepsARuleChangedElsewhere() async throws {
        let (world, anna) = try await world()
        await world.mail.changeAccounts { $0.gateUntil["gate.\(anna).send"] = "2026-11-25T14:32:00Z" }
        let shown = try #require(await world.app.agentRules()?.first { $0.kind == .send })
        await world.mail.changeAccounts { $0.settings["gate.\(anna).send"] = .string("never") }
        #expect(await world.app.endAgentLeave(shown))
        #expect(await world.mail.accountsFake.settings["gate.\(anna).send"]?.string == "never")
    }

    @Test func aLeavesEndReadsWithAnOffset() {
        let utc = EngineSetting.instant("2026-11-25T14:32:00Z")
        #expect(utc != nil)
        #expect(EngineSetting.instant("2026-11-25T15:32:00.5+01:00") == utc?.addingTimeInterval(0.5))
        #expect(EngineSetting.instant("soon") == nil)
    }

    @Test func aRuleTheEngineRefusesIsNotSaved() async throws {
        let (world, anna) = try await world()
        await world.mail.changeAccounts { $0.refusedSettings["gate.\(anna).send"] = "declined" }
        let send = try #require(await world.app.agentRules()?.first { $0.kind == .send })
        #expect(await !world.app.setAgentRule(send, to: "never"))
    }
}
