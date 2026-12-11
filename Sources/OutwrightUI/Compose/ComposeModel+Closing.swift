// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

extension ComposeModel {
    /// What ✕ does: close at once, or ask whether to delete or save the draft.
    public enum CloseChoice: Sendable, Equatable {
        case close, ask
    }

    /// ✕ can close the message: not while it is being sent, which ends first.
    public var canClose: Bool { !isSending }

    /// ✕ leaves the sheet at once, asking nothing: the message is being sent or kept, and the sheet
    /// gone hands what is left to `AppModel.composeGone`, which says a failure in the list.
    public var leavesAtOnce: Bool { isSending || isClosing }

    /// With changes ✕ asks (Delete draft, Save draft, Cancel); without, it just closes.
    public var closeChoice: CloseChoice { hasChanges && !isFinished ? .ask : .close }

    /// Keeps the message in Drafts when it changed; does nothing after `send` or `discard`. When the
    /// draft can't be kept it throws and the message stays open, so nothing is lost unasked. A close
    /// asked while one is under way waits for it and ends as it does.
    public func close() async throws(ComposeError) {
        if let closing { return try await closing.value.get() }
        let task = Task { @MainActor [weak self] () -> Result<Void, ComposeError> in
            guard let self else { return .success(()) }
            do throws(ComposeError) {
                try await self.closeNow()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        closing = task
        isClosing = true
        defer {
            closing = nil
            isClosing = false
        }
        try await task.value.get()
    }

    private func closeNow() async throws(ComposeError) {
        // Being sent (the sheet went another way than ✕, which waits): the send ends first, and a
        // send that failed leaves the message to be kept.
        await waitUntil { !isSending }
        guard !isFinished else { return }
        await readEditor()
        guard hasChanges else {
            isFinished = true
            return
        }
        _ = try await write(send: false)
        isFinished = true
    }

    /// Delete draft: the copy kept in Drafts (a draft opened again, or one kept on the way to the
    /// background) is deleted; a message never saved just closes. Nothing more is saved. When the
    /// delete is refused it throws and the message stays open.
    public func discardDraft() async throws(ComposeError) {
        // The message being sent is the draft: it is not deleted under the send.
        guard !isSending else { throw .alreadySending }
        // A keep on its way makes the draft to delete.
        await writesDone()
        if let id = draftID {
            let outcomes: [MailOutcome]
            do throws(ClientError) {
                outcomes = try await client.change(.delete([id]))
            } catch {
                throw .store
            }
            guard outcomes.allSatisfy(\.isOK) else { throw .store }
            draftID = nil
        }
        isFinished = true
    }

    /// ✕: keeps the draft and says true, or holds why it could not in `keepFailure` and stays open.
    func closeAsked() async -> Bool {
        guard canClose else { return false }
        do throws(ComposeError) {
            try await close()
            return true
        } catch {
            keepFailure = error
            return false
        }
    }

    /// The app is going to the background: what is written is kept, or `keepFailure` says why not.
    func keepInTheBackground() async {
        _ = await keptForQuit()
    }

    /// What is written is kept (true), or `keepFailure` says why not (false).
    func keptForQuit() async -> Bool {
        keepsForQuit += 1
        defer { keepsForQuit -= 1 }
        do throws(ComposeError) {
            try await keep()
            return true
        } catch {
            keepFailure = error
            return false
        }
    }

    /// The owner chose to throw the changes away: nothing is saved (a draft opened again stays as it was).
    public func discard() {
        isFinished = true
    }
}
