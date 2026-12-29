// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

extension AppModel {
    /// What the app reads and tells once the engine answers: the lists first (they read at once),
    /// then, each beside the others, an upgrade's handover with the accounts and folders read and
    /// what hangs on them (the badge, the exports, attention), the zone (which the calendar's reads
    /// wait for), the connection, the bell and the signature, and the push token handed beside it
    /// all (#305). No step waits for another but where one reads what the other brings. A
    /// suspension meanwhile (the app started in the background, or left soon after) makes most of it
    /// do nothing: it is marked to run again at the next return to the front.
    func engineAnswered() async {
        await Self.$answering.withValue(true) { await engineAnsweredRun() }
    }

    private func engineAnsweredRun() async {
        let suspensions = engineSuspensions
        // Sent to the background as it answered (a launch there), it is cut short from the outset: a
        // return meanwhile reads it again (#332).
        engineStartCutShort = engineSuspended
        // A list made before the engine answered (at launch) lists now, before anything else asks.
        engineAnsweredAgain()
        // Taking the token waits for a renewal under way on the engine, which may call the relay.
        push.handPushTokenInTurn()
        // Each beside the others (tasks of their own, which carry `answering`).
        let screens = Task { await readWhatTheScreensShow() }
        let zone = Task {
            // The engine keeps the phone's zone only while it runs, and lays the events out in it:
            // the calendar's reads wait for it.
            await tellEngineTheZone()
            engineKnowsZone = true
        }
        let connection = Task { await tellEngineTheConnection(again: true) }
        let bell = Task { await push.tellEngineTheBell() }
        let signature = Task { await settings.tellEngineTheDefaultSignature() }
        await zone.value
        await connection.value
        await bell.value
        await signature.value
        let readingNow = await screens.value
        guard readingNow else { return }
        engineStartCutShort = engineSuspended || engineSuspensions != suspensions
    }

    /// An upgrade's handover first (the accounts it brings are the ones read next), then the
    /// accounts and the folders, and what follows from them. False when another reading is still
    /// handing over: that one reads the accounts once they are all here.
    private func readWhatTheScreensShow() async -> Bool {
        await handover.run()
        guard !handover.running else { return false }
        await reloadEngineAccounts()
        await reloadEngineFolders()
        // Once shown, the badge is counted on the engine that answers now: a daemon reached late
        // or restarted counted nothing meanwhile, and may have lost the Focused setting.
        countBadge(tellingFocus: true)
        await followPhoneExports()
        // What needs the owner's attention, read once here; then on the engine's `attention`.
        lookAgainAtAttention()
        push.askToNotifyIfAnyOn()
        return true
    }

    /// The engine answers again (started, or resumed): every list reads again what it may have
    /// asked in vain, and the screens keyed on `engineAnswers` load.
    func engineAnsweredAgain() {
        engineAnswers &+= 1
        // A removal the suspension cut off goes on.
        Task { await settings.finishRemovals() }
        mailListeners.removeAll { $0.listener == nil }
        for entry in mailListeners { entry.listener?.engineStarted() }
    }

    /// Whether a return to the front reads again what a start reads: that reading was cut short,
    /// or an upgrade's handover has not gone through yet.
    var engineStartedAgainOnResume: Bool {
        engineStartCutShort || handover.outstanding
    }
}
