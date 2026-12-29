// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// The message written through the engine, one write after another.
extension ComposeModel {
    /// Writes the message as it is now through the engine, after any write still under way: the
    /// first one as what it starts as, every later one as the draft kept.
    func write(
        send: Bool, asked: SendProtection? = nil, chosen: Bool = false
    ) async throws(ComposeError) -> WriteAnswer {
        let previous = lastWrite
        let task = Task { @MainActor [weak self] () -> Result<WriteAnswer, ComposeError> in
            await previous?.value
            guard let self else { return .failure(.store) }
            return await self.writeNow(send: send, asked: asked, chosen: chosen)
        }
        lastWrite = Task { _ = await task.value }
        return try await task.value.get()
    }

    /// Returns once `done` holds; it is checked again whenever a send ends or a file is read.
    func waitUntil(_ done: () -> Bool) async {
        while !done() {
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    func wakeWaiters() {
        let woken = waiters
        waiters = []
        for waiter in woken { waiter.resume() }
    }

    /// Returns once every write so far has ended.
    func writesDone() async {
        while let last = lastWrite {
            await last.value
            if lastWrite == last { return }
        }
    }

    func writeNow(send: Bool, asked: SendProtection?, chosen: Bool) async -> Result<WriteAnswer, ComposeError> {
        guard !writeUnconfirmed else { return .failure(.notConfirmed) }
        guard attachmentBytes <= attachmentLimit else { return .failure(.tooLarge) }
        let protect = send ? sendProtect(asked) : keptProtect()
        let body = outgoingBody
        let message = WriteRequest(
            kind: draftID == nil ? startKind : .draft, id: draftID ?? startID, account: from, from: senderEmail,
            to: to, cc: cc, bcc: bcc, subject: subject, text: body.text, html: body.html, files: outgoingFiles,
            send: send, protect: protect, hold: send && sendHold > 0 ? sendHold : nil)
        let client = client
        let (written, unconfirmed) = await EngineClient.writing { () throws(ClientError) in
            try await client.write(message, chosen: chosen)
        }
        switch written {
        case .success(let answer):
            draftID = answer.draft
            if send, sendHold > 0, let pending = answer.pending {
                held = HeldSend(pending: pending, draft: answer.draft, account: from, hold: .seconds(sendHold))
            }
            if let protect { protectionMemo.kept = protect }
            return .success(answer)
        case .failure(let error):
            // Not answered, or cut off after it went: the engine may have done it. A new message's
            // draft or a send is not written again, which could make a second draft or send it twice.
            guard !unconfirmed else {
                if draftID == nil || send { writeUnconfirmed = true }
                return .failure(.notConfirmed)
            }
            return .failure(failure(error))
        }
    }

    /// Why the engine did not take the message, as the sheet says it.
    func failure(_ error: ClientError) -> ComposeError {
        guard case let .engine(code, _, _) = error else { return .store }
        switch code {
        case "too_large", "upload_needed": return .tooLarge
        case "no_folder": return .noDraftsFolder
        case "protection_unavailable": return .protectionUnavailable
        case "key_missing", "owner_choice":
            // The engine asks the owner's word to send it unencrypted: the sheet asks as it does
            // for recipients without a key.
            let all = to + cc + bcc
            let keyless = protection.map { Self.missingKeys(all, in: $0) } ?? []
            return .needsProtectionChoice(missing: keyless.isEmpty ? Self.once(all) : keyless)
        case "send_pending": return .alreadySending
        case "resolve_failed", "original_unavailable": return .notWritable
        default: return .store
        }
    }
}
