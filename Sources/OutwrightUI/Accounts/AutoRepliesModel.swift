// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
import OutwrightClient

/// An account's automatic replies (out of office) on their page: read from the engine at once, and
/// each change shown at once and sent; one the engine could not keep puts the last state back.
@Observable @MainActor
final class AutoRepliesModel {
    @ObservationIgnored private let app: AppModel
    let account: String
    /// The replies as last read or set; nil before the first read.
    private(set) var state: AutoReplies?
    /// The last change could not be kept.
    private(set) var failed = false
    /// Turned on here and not sent yet: it waits for the message, so no one gets an empty or old
    /// reply while the owner writes.
    private(set) var isStaged = false
    /// The last state the engine answered, and the number of the change it answered; each change
    /// sent gets the next number, and only the newest's answer shows.
    @ObservationIgnored private var confirmed: AutoReplies?
    @ObservationIgnored private var sent = 0
    @ObservationIgnored private var answered = 0

    init(app: AppModel, account: String, state: AutoReplies? = nil) {
        self.app = app
        self.account = account
        self.state = state
        confirmed = state
    }

    func load() async {
        let account = account
        let read = await app.onEngine { client throws(ClientError) in try await client.autoReplies(account: account) }
        if let read {
            state = read
            confirmed = read
        }
    }

    /// The switch, the message and the rest: not for replies another app set, nor while the
    /// account must sign in again.
    var isEditable: Bool { state.map { $0.isOffered && !$0.setElsewhere && !$0.needsSignIn } ?? false }
    var showsPeriod: Bool { isEditable && state?.canSchedule == true && state?.enabled == true }
    var showsAudience: Bool { isEditable && state?.canAudience == true && state?.enabled == true }
    var showsOutsideMessage: Bool { showsAudience && state?.audience != "organization" }
    var hasPeriod: Bool { state?.start != nil }
    var repliesOnlyInside: Bool { state?.audience == "organization" }
    var hasOutsideMessage: Bool { !(state?.externalMessage.isEmpty ?? true) }

    /// On waits for the message (isStaged); off is sent at once, or only undone here when on was
    /// never sent.
    func setEnabled(_ isOn: Bool) async {
        guard isEditable, var shown = state, shown.enabled != isOn else { return }
        if isOn {
            shown.enabled = true
            state = shown
            isStaged = true
            return
        }
        if isStaged {
            isStaged = false
            shown.enabled = false
            state = shown
            return
        }
        await apply { $0.enabled = false }
    }

    /// The message as written; replies turned on here are sent with it, once it says something.
    func setMessage(_ text: String) async {
        if isStaged {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            isStaged = false
            await apply(always: true) { $0.message = text }
            return
        }
        await apply { $0.message = text }
    }

    /// The owner leaves the page with the message as typed: what is staged is sent with it, or
    /// undone when there is nothing to say.
    func leave(message: String) async {
        await setMessage(message)
        if isStaged, var shown = state {
            isStaged = false
            shown.enabled = false
            state = shown
        }
    }

    /// The account's replies, read again after each pause while the engine has not looked at its
    /// server yet (the first visit to the account's settings starts that look). `sleep` makes each
    /// pause (tests end them by hand).
    static func readDecided(
        app: AppModel, account: String, pauses: [Duration],
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async -> AutoReplies? {
        var read = await app.onEngine { client throws(ClientError) in try await client.autoReplies(account: account) }
        for pause in pauses where read?.path.isEmpty == true {
            try? await sleep(pause)
            if Task.isCancelled { break }
            read = await app.onEngine { client throws(ClientError) in try await client.autoReplies(account: account) }
        }
        return read
    }

    /// A period starts at the next full hour and runs a day, as a first guess the owner moves.
    func setPeriod(_ isOn: Bool, now: Date = Date()) async {
        await apply { setting in
            guard isOn else {
                setting.start = nil
                setting.end = nil
                return
            }
            let hour = DateComponents(minute: 0)
            let start = Calendar.current.nextDate(after: now, matching: hour, matchingPolicy: .nextTime) ?? now
            setting.start = start
            setting.end = start.addingTimeInterval(24 * 60 * 60)
        }
    }

    func setStart(_ start: Date) async {
        await apply { setting in
            let length = (setting.end ?? start).timeIntervalSince(setting.start ?? start)
            setting.start = start
            if let end = setting.end, end <= start { setting.end = start.addingTimeInterval(max(length, 60 * 60)) }
        }
    }

    func setEnd(_ end: Date) async {
        await apply { setting in
            guard let start = setting.start, end > start else { return }
            setting.end = end
        }
    }

    func setOnlyInside(_ isOn: Bool) async {
        await apply { setting in
            setting.audience = isOn ? "organization" : "all"
            if isOn { setting.externalMessage = "" }
        }
    }

    func setOutsideMessage(_ isOn: Bool) async {
        await apply { $0.externalMessage = isOn ? $0.message : "" }
    }

    func setOutsideText(_ text: String) async { await apply { $0.externalMessage = text } }

    /// Shows the change at once and sends it (`always`: even when it changes nothing shown, as the
    /// staged switch). Only the newest change's answer shows; a refused one puts back what the engine
    /// last answered.
    private func apply(always: Bool = false, _ change: (inout AutoReplySetting) -> Void) async {
        guard isEditable, let before = state else { return }
        var setting = before.setting
        change(&setting)
        guard always || setting != before.setting else { return }
        var shown = before
        shown.enabled = setting.enabled
        shown.message = setting.message
        shown.start = setting.start
        shown.end = setting.end
        shown.audience = setting.audience
        shown.externalMessage = setting.externalMessage
        shown.refused = ""
        state = shown
        sent += 1
        let number = sent
        let account = account
        let sending = setting
        let kept = await app.onEngine { client throws(ClientError) in
            try await client.setAutoReplies(account: account, sending)
        }
        if let kept, number > answered {
            answered = number
            confirmed = kept
        }
        guard number == sent else { return }
        failed = kept == nil
        state = kept ?? confirmed ?? before
        if kept != nil { await app.updateAttention() }
    }

    /// Whether the account's settings show the row: its server keeps automatic replies.
    static func showsRow(_ state: AutoReplies?) -> Bool { state?.isOffered == true }
}
