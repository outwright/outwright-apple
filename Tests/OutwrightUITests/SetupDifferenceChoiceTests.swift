// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Testing

@testable import OutwrightUI

/// What the device already has that differs from the file: after the button, the engine asks each
/// difference in turn, and the screen shows each as its question until it is answered.
@MainActor @Suite struct SetupDifferenceChoiceTests {
    /// A file opened to its preview, on an engine that finds the differences given.
    func previewing(_ differences: [FakeSetup.Difference]) async throws -> Shown {
        let fake = FakeSetup()
        fake.change { $0.differences = differences }
        let file = try SetupModelTests.file(fake)
        let model = try await SetupModelTests.model(fake)
        await model.open(file)
        await model.enter(SetupModelTests.typed)
        return Shown(model: model, fake: fake, file: file)
    }

    struct Shown {
        let model: SetupModel
        let fake: FakeSetup
        let file: URL
    }

    static let password = FakeSetup.Difference(kind: "accountSecret", account: "pat@example.org", id: "secret:pat")
    static let signature = FakeSetup.Difference(kind: "signature", account: "pat@example.org", id: "signature:pat")

    /// Waits for the model to ask, and returns what it asks.
    func asked(_ model: SetupModel) async throws -> SetupQuestion? {
        try await waitUntil { model.question != nil }
        return model.question
    }

    @Test func buttonWithNoDifferenceRestoresAtOnce() async throws {
        let shown = try await previewing([])
        defer { SetupModelTests.remove(shown.file) }

        await shown.model.restore()

        #expect(shown.model.question == nil)
        guard case .report = shown.model.state else {
            Issue.record("no report: \(shown.model.state)")
            return
        }
    }

    @Test func differencesAreAskedOneAtATimeAfterTheButton() async throws {
        let shown = try await previewing([Self.password, Self.signature])
        let model = shown.model
        defer { SetupModelTests.remove(shown.file) }
        // Nothing is asked before the button.
        #expect(model.question == nil)

        let restoring = Task { await model.restore() }
        let first = try await asked(model)
        #expect(first?.kind == .accountSecret)
        #expect(first?.text.english.contains("pat@example.org") == true)
        #expect(first?.use.english == "Use it")
        model.answer(useOther: true)

        try await waitUntil { model.question?.kind == .signature }
        #expect(model.question?.kind == .signature)
        model.answer(useOther: false)
        await restoring.value

        #expect(model.question == nil)
        #expect(shown.fake.state.answers.map(\.text) == ["use", "use", "keep"])
        guard case .report(let report) = model.state else {
            Issue.record("no report: \(model.state)")
            return
        }
        #expect(report.replaced == [SetupItem(kind: .account, label: "pat@example.org")])
    }

    /// An account switched off goes to the engine as left off; the switches change only while the
    /// list waits for the button.
    @Test func accountSwitchedOffIsLeftOff() async throws {
        let shown = try await previewing([Self.password])
        let model = shown.model
        defer { SetupModelTests.remove(shown.file) }
        #expect(model.isIncluded("pat@example.org"))

        model.setIncluded("Pat@example.org", false)
        #expect(!model.isIncluded("pat@example.org"))
        await model.restore()
        model.setIncluded("pat@example.org", true)
        #expect(!model.isIncluded("pat@example.org"))

        #expect(model.question == nil)
        #expect(shown.fake.state.answers == [EngineAnswer(text: "use", leaveOff: ["pat@example.org"])])
        guard case .report(let report) = model.state else {
            Issue.record("no report: \(model.state)")
            return
        }
        #expect(report.skipped.map(\.reason) == [.leftOff])
    }

    /// A new file opened while a question is up ends that question: the engine is told to stop.
    @Test func aNewPreviewForgetsAnUnfinishedQuestion() async throws {
        let shown = try await previewing([Self.password])
        let model = shown.model
        defer { SetupModelTests.remove(shown.file) }
        let restoring = Task { await model.restore() }
        _ = try await asked(model)

        await model.open(shown.file)
        await restoring.value
        #expect(model.question == nil)
        #expect(model.state == .entry(problem: nil))
        try await waitUntil { shown.fake.state.answers.last == EngineAnswer(text: "cancel") }
    }

    #if canImport(AppKit)
    /// Quit closes the question's alert too: the import stops, and nothing is added.
    @Test func quittingEndsAnUnansweredQuestion() async throws {
        let shown = try await previewing([Self.password])
        let model = shown.model
        defer { SetupModelTests.remove(shown.file) }
        let restoring = Task { await model.restore() }
        _ = try await asked(model)
        let host = NSHostingView(rootView: Color.clear.setupQuestion(model))
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
        host.layoutSubtreeIfNeeded()

        QuitSheets.close()

        try await waitUntil { model.question == nil }
        try await waitUntil { shown.fake.state.answers.last == EngineAnswer(text: "cancel") }
        // A question left open (the fault) must not hang the test.
        model.endQuestions()
        await restoring.value
        withExtendedLifetime(host) {}
    }
    #endif

    /// The question goes as soon as it is answered, so the alert never shows it again for a moment.
    @Test func answeringClearsTheQuestionAtOnce() async throws {
        let shown = try await previewing([Self.password])
        defer { SetupModelTests.remove(shown.file) }
        let restoring = Task { await shown.model.restore() }
        _ = try await asked(shown.model)

        shown.model.answer(useOther: false)
        #expect(shown.model.question == nil)
        await restoring.value
    }

    /// A question's words are the engine's, in the interface's language, shown as one line.
    @Test func aQuestionsTextIsShownAsOneLine() {
        #expect(SetupTextCleaning.line("Use it\u{202E} here\nnow") == "Use it here now")
        #expect(SetupTextCleaning.line(String(repeating: "a", count: 2000)).count == SetupTextCleaning.longest)
    }
}
