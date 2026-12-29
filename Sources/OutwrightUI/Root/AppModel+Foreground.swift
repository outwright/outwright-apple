// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// Bringing the mail in step, and the app's trips to the front and the background.
extension AppModel {
    public func refresh() async {
        await refreshOnEngine(.all)
        await reloadEngineAccounts()
        await updateAttention()
    }

    /// The Mac's Sync button: everything is brought in step, and the engine answers as soon as it
    /// has started (`wait` no). The work shows as it goes (the `activity` and `sync` broadcasts), the
    /// lists follow their broadcasts, and nothing is read here meanwhile.
    /// A failure is told over the list (`refreshFailed`).
    public func syncNow() async {
        let synced = await onEngineResult { client throws(ClientError) in
            try await client.refresh(area: .all, wait: false)
        }
        refreshTold(synced.map { _ in () })
    }

    /// A pull on the list: what it shows (the folder, or every account's Inbox) is brought in step
    /// before the pull ends, and nothing else. The other folders, contacts and calendars come with
    /// the engine's own syncs: at its start and resume, and every 15 minutes.
    public func pullRefresh() async {
        let folder = scope.folder
        let pulled = await onEngineResult { client throws(ClientError) in
            try await client.refresh(area: .shown, folder: folder)
        }
        refreshTold(pulled.map { _ in () })
        await updateAttention()
    }

    /// How the owner's Sync or pull went: a failure is told over the list, unless the engine is gone
    /// (it is said apart).
    private func refreshTold(_ answer: Result<Void, ClientError>) {
        switch answer {
        case .success: refreshFailed = false
        case .failure: refreshFailed = engineStatus != .gone
        }
    }

    /// The app came to the front (the engine resumed, which watches its Inboxes) or went to the
    /// background (the engine suspended). A trip to the background waits for the change before it,
    /// and is dropped when a return came after it was queued, so a quick trip can't stop the
    /// watchers the return started. A return waits for no trip: it starts at once, and the engine
    /// ends a suspension under way.
    /// In the background the engine is suspended within `grace`, the time the background task gives
    /// (what runs then gets it to end), counted from now: what waits before the suspension (an
    /// earlier change, the pending move, the drafts kept) spends it too, so the files are let go
    /// before the task ends. On the return to the front it is resumed, or reached again when it was
    /// gone.
    @discardableResult
    public func sceneChanged(toActive active: Bool, grace: Duration = AppModel.engineGrace) -> Task<Void, Never> {
        // The move or delete waiting out its undo window goes to the engine at once, and the
        // engine is suspended only once it has.
        var committed: Task<Void, Never>?
        if !active {
            committed = pendingMail.commitNow()
        }
        if active { return returnToFront(updatingAttention: true) }
        let previous = phaseChange
        // At once: nothing more is asked of the engine from here on.
        engineSuspended = true
        let generation = phaseGeneration
        // What is written in an open message is kept before the engine is suspended.
        let drafts = openCompose.compactMap(\.model)
        let clock = graceClock
        let deadline = clock() + grace
        let change = Task {
            await previous?.value
            await committed?.value
            for draft in drafts { await draft.keepInTheBackground() }
            await releaseHeldSends()
            await engineToBackground(grace: max(deadline - clock(), .zero), generation: generation)
        }
        phaseChange = change
        return change
    }

    /// The return to the front, started at once: only another return, which may be reaching the
    /// engine, goes before it. Later trips to the background wait for it.
    @discardableResult
    func returnToFront(updatingAttention: Bool = false) -> Task<Void, Never> {
        phaseGeneration &+= 1
        let previousReturn = frontChange
        let change = Task {
            await previousReturn?.value
            await engineToFront()
            // A launch in the background left the badge and push's work for this return.
            if let followUps = launchFollowUps {
                launchFollowUps = nil
                await followUps()
            }
        }
        frontChange = change
        let previous = phaseChange
        phaseChange = Task {
            await previous?.value
            await change.value
        }
        if updatingAttention {
            // What went wrong while away, and what the modules see now.
            frontFollowUps = Task {
                await change.value
                await updateAttention()
            }
        }
        return change
    }

    /// The phone moved to another network: the watching starts again on new connections, after
    /// any change of phase under way (in the background it does nothing).
    @discardableResult
    public func networkChanged() -> Task<Void, Never> {
        let previous = phaseChange
        let change = Task {
            await previous?.value
            // In the background, or before the engine answers, it does nothing: the return to the
            // front is chained behind this, and a start watches on its own.
            guard engineStatus == .ready, !engineSuspended else { return }
            await onEngine { client throws(ClientError) in try await client.networkChanged() }
        }
        phaseChange = change
        return change
    }
}

/// Whether the system last said the connection is metered (nil until it said anything), and what
/// the engine now running was last told of it.
struct MeteredWord {
    var said: Bool?
    var told: Bool?
}

extension AppModel {
    /// The system's network path now: metered when it is expensive (mobile data, a hotspot) or
    /// constrained (Low Data Mode). The engine is told when that changed, after any change of phase
    /// under way; a suspended engine is told on the return to the front.
    @discardableResult
    public func networkPath(expensive: Bool, constrained: Bool) -> Task<Void, Never> {
        metered.said = expensive || constrained
        let previous = phaseChange
        let change = Task {
            await previous?.value
            await tellEngineTheConnection(again: false)
        }
        phaseChange = change
        return change
    }

    /// Tells the engine whether the connection is metered, which it cannot see where it runs: at
    /// its start (`again`), and when the system's word differs from what it was told.
    func tellEngineTheConnection(again: Bool) async {
        guard let said = metered.said, again || metered.told != said else { return }
        guard engineStatus == .ready, !engineSuspended else { return }
        if await onEngine({ client throws(ClientError) in try await client.connectionMetered(said) }) != nil {
            metered.told = said
        }
    }
}

extension AppModel {
    /// Quit on the Mac: every sheet the app shows is closed, and nothing that waited for one opens,
    /// since macOS keeps an app with a sheet open from quitting. The screens' own sheets, alerts and
    /// dialogs, in every window, are told to close (`closesForQuit`, `closesForEvents`). Drafts are
    /// kept by `prepareToQuit`, which comes next.
    public func closeSheetsForQuit() {
        (pendingCompose, pendingPerson, pendingEvent, pendingEventEditor) = (nil, nil, nil, nil)
        setup.pendingSetupFile = nil
        afterCardClosed = nil
        (composeRequest, personToShow, eventToShow, contactEditor, eventEditor) = (nil, nil, nil, nil, nil)
        quickEvent = nil
        (isAddingAccount, isShowingSettings, isShowingHelp, setup.isBringingSetup) = (false, false, false, false)
        setup.setupFileToOpen = nil
        signInFailure = nil
        usage.view.quitting = true
        ownerConfirms?.quitting()
        stopReachingDaemon()
        if !searchInColumns { isSearching = false }
        if !openLocalSheets.isEmpty {
            localSheetCloses &+= 1
            openLocalSheets = []
        }
        QuitSheets.close()
    }

    /// The system refused to quit: the question may be put again.
    public func quitAbandoned() {
        usage.view.quitting = false
        ownerConfirms?.quitAbandoned()
        // A daemon that went while the Quit was on is reached again.
        if engineStatus == .gone { reachDaemonAgain() }
    }

    /// The app is quitting (the Mac's Quit): the move or delete waiting out its undo window goes to
    /// the engine now, and what is written in an open message is kept, as on the way to the background.
    /// The engine is neither suspended nor stopped: the daemon runs on without the app. False when an
    /// open message could not be kept: its window says why, and the app stays.
    @discardableResult
    public func prepareToQuit() async -> Bool {
        await pendingMail.commitNow().value
        var kept = true
        for draft in openCompose.compactMap(\.model) {
            let saved = await draft.keptForQuit()
            kept = kept && saved
        }
        // What a closing settings screen saves reaches the engine before the app goes.
        let saves = closingSaves
        closingSaves = []
        for save in saves { await save.value }
        return kept
    }

    /// A message is open in compose: Quit waits for it to be kept or told, never cutting it off.
    public var hasOpenDrafts: Bool {
        openCompose.contains { $0.model.map { !$0.isFinished } ?? false }
    }
}
