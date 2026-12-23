// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// What the app reads and tells once the engine answers, at its start and on a return that reads it again.
extension AppModel {
    /// What the app reads and tells once the engine answers: an upgrade's handover, the accounts
    /// and folders read, the lists listing; then what they do not depend on told (the connection,
    /// the bell, the signature), each a round trip the lists never wait for (#311), and the push
    /// token handed beside it all (#305). A suspension meanwhile (the app started in the
    /// background, or left soon after) makes most of it do nothing: it is marked to run again at
    /// the next return to the front.
    func engineAnswered() async {
        let suspensions = engineSuspensions
        // Sent to the background as it answered (a launch there), it is cut short from the outset: a
        // return meanwhile reads it again (#332).
        engineStartCutShort = engineSuspended
        // Taking the token waits for a renewal under way on the engine, which may call the relay.
        push.handPushTokenInTurn()
        // An upgrade's handover first: the accounts it brings are the ones read next.
        await handover.run()
        // Another reading is still handing over: it reads the accounts once they are all here.
        let readingNow = !handover.running
        // The engine keeps the phone's zone only while it runs, and lays the events out in it: told
        // before the accounts are read, which the calendar reads on, and before the screens load.
        await tellEngineTheZone()
        engineKnowsZone = true
        if readingNow {
            await reloadEngineAccounts()
            await reloadEngineFolders()
        }
        // A list made before the engine answered (at launch) lists now.
        if readingNow { engineAnsweredAgain() }
        await tellEngineTheConnection(again: true)
        await push.tellEngineTheBell()
        await settings.tellEngineTheDefaultSignature()
        guard readingNow else { return }
        // Once shown, the badge is counted on the engine that answers now: a daemon reached late
        // or restarted counted nothing meanwhile, and may have lost the Focused setting.
        countBadge(tellingFocus: true)
        await followPhoneExports()
        // What needs the owner's attention, read once here; then on the engine's `attention`.
        lookAgainAtAttention()
        push.askToNotifyIfAnyOn()
        engineStartCutShort = engineSuspended || engineSuspensions != suspensions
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
