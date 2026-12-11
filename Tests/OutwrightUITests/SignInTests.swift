// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightUI

/// Holds a script until the test, or another command, lets it go.
private actor Latch {
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if open { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Whether it was let go before the tests' wait ran out.
    func waited() async -> Bool {
        (try? await waitUntilAsync("the latch let go") { open }) != nil
    }

    func release() {
        open = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

/// Signing in to an account in the system's sign-in sheet (the engine listens for the redirect):
/// the sheet closes when the sign-in answers, closing it cancels the sign-in, and a failure says
/// why in the owner's terms.
private let signedIn: JSONValue = .object([
    "account": .object([
        "id": .string("a1"), "name": .string("Anna"), "address": .string("anna@example.org"),
        "provider": .string("microsoft")
    ])
])

@MainActor @Suite struct SignInTests {
    /// The app on an engine whose sign-in waits until the job is cancelled (then ends `cancelled`)
    /// or, with `answers`, answers the account at once.
    private func app(answers: Bool) async -> (AppModel, ScriptedEngine) {
        let engine = ScriptedEngine()
        let cancelled = Latch()
        await engine.setSessionScript { [engine] request, _, session in
            switch request.command {
            case "accounts.signin":
                guard !answers else { return [ScriptedEngine.result(signedIn)] }
                await engine.emit(
                    ScriptedEngine.progress("The browser is open at login.example.org: sign in there."), session: session)
                // The sign-in's own wait, bounded here: a sign-in never cancelled fails.
                guard await cancelled.waited() else { return [ScriptedEngine.error("server_failed")] }
                // As the engine ends a cancelled job: the command's own failure.
                return [ScriptedEngine.error("accounts.signin_failed", "cancelled")]
            default:
                return [ScriptedEngine.result(.object([:]))]
            }
        }
        await engine.setCancelHandler { _ in await cancelled.release() }
        let app = AppModel(client: AppModel.engineClient(engine), host: FakeEngineHost(engine: engine))
        await app.startEngine()
        return (app, engine)
    }

    @Test func theSheetClosesWhenTheSignInAnswers() async throws {
        let (app, _) = await app(answers: true)
        let closed = Mutex(0)
        app.setup.signInSheet = SignInSheetControl(close: { closed.withLock { $0 += 1 } })
        let account = try await app.setup.signIn(email: "anna@example.org", provider: "microsoft")
        #expect(account.id == "a1")
        #expect(closed.withLock { $0 } == 1)
    }

    /// Cancel on the sheet ends the engine's sign-in (its job cancelled) at once, not after the
    /// sign-in's five minutes, and nothing is said.
    @Test func cancellingTheSheetCancelsTheSignIn() async throws {
        let (app, engine) = await app(answers: false)
        let closed = Mutex(0)
        app.setup.signInSheet = SignInSheetControl(close: { closed.withLock { $0 += 1 } })
        let signingIn = Task { () -> ProviderSignInError? in
            do throws(ProviderSignInError) {
                _ = try await app.setup.signIn(email: "anna@example.org", provider: "microsoft")
                return nil
            } catch {
                return error
            }
        }
        try await waitUntilAsync("the sign-in asked of the engine") {
            await engine.commands.contains(where: { $0.command == "accounts.signin" })
        }
        app.setup.cancelSignIn()
        let outcome = await signingIn.value
        #expect(outcome == .cancelled)
        #expect(await engine.cancelledCommands.map(\.command) == ["accounts.signin"])
    }

    /// Each reason the engine gives for a failed sign-in is told the owner in words of its own (the
    /// owner's no on the page too); the sheet closed says nothing.
    @Test func aFailedSignInSaysWhy() {
        let reasons = ["declined", "needs_approval", "unreachable", "no_address", "already_added", "other_account", "failed"]
        var texts: Set<String> = []
        for reason in reasons {
            let error = ClientError.engine(code: "server_failed", message: "", payload: .object(["reason": .string(reason)]))
            guard case .failed(let text) = AccountSetupModel.signInError(error) else {
                Issue.record("\(reason) said nothing")
                continue
            }
            texts.insert(text)
        }
        #expect(texts.count == reasons.count)
        #expect(AccountSetupModel.signInError(.engine(code: "cancelled", message: "", payload: nil)) == .cancelled)
    }
}
