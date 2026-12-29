// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// What the owner chose for recipients who can't receive a protected message.
public enum ProtectionChoice: Sendable, Equatable {
    case none
    /// Send the message as it is, to everyone.
    case sendPlain
    /// Leave those recipients out and protect the message for the rest.
    case removeKeyless
}

/// What a message is asked to be sent with, and whether the owner chose it plain where it should
/// have been protected.
struct SendProtection: Equatable {
    var protect: MessageProtect
    var plainChosen = false
}

/// What compose keeps of protection between looks.
struct ProtectionMemo {
    /// The kind the draft was kept with when it was opened, when it was kept encrypted (`.both`
    /// encrypted and signed, `.encrypt` encrypted only).
    var keptKind: MessageProtect?
    /// What the draft is kept with now, as far as this compose knows (nil: not kept yet).
    var kept: MessageProtect?
    /// The protection compose chose, with the address it chose it for.
    var chosen: (sender: ComposeSender, screen: (any ProtectionUI)?)?
    /// Counts the questions asked of the protection: only the newest one's answer is kept.
    var asked = 0
}

/// Protecting a message: what the build's protection says of it, and what it is sent with.
extension ComposeModel {
    /// The account the message is from, as the protection's screens take it: seen as the extra
    /// address chosen, so its own keys, certificates and settings protect the message.
    var modelAccount: EngineAccount? {
        guard let account = protectionAccount(from) else { return nil }
        guard !fromAddress.isEmpty else { return account }
        let name = self.account?.senders.first { $0.address.caseInsensitiveCompare(fromAddress) == .orderedSame }?.name
        return account.seen(as: fromAddress, name: name ?? "")
    }

    /// The screens of the protection this message is written with: the one given, else the
    /// highest-ranked of the build's for the address it is from, chosen once per address (and
    /// again on each `refreshProtection`, as the account's setup may have changed), not on each look.
    var protectionUI: (any ProtectionUI)? {
        if let fixedProtectionUI { return fixedProtectionUI }
        guard let account = modelAccount else { return protectionScreens.first }
        if let chosen = protectionMemo.chosen, chosen.sender == sender { return chosen.screen }
        let screen = ProtectionScreens.forCompose(protectionScreens, account: account)
        protectionMemo.chosen = (sender, screen)
        return screen
    }

    /// Asks the protection again for the current recipients; called when they change, not per keystroke.
    /// False when the answer came for recipients, an address or a lock that changed meanwhile, or a newer
    /// question was asked, and was dropped.
    @discardableResult
    public func refreshProtection() async -> Bool {
        protectionMemo.chosen = nil
        guard let protectionUI, let account = modelAccount, !hasCalendar else {
            protection = nil
            return true
        }
        let asked = (to + cc + bcc, sender, ownerLock, ownerSign)
        protectionMemo.asked &+= 1
        let question = protectionMemo.asked
        var answer = await protectionUI.compose(
            recipients: asked.0, account: account, original: original,
            ownerLock: ownerLock, ownerSign: ownerSign)
        // An answer to an earlier question (recipients, address or a choice changed meanwhile, or asked
        // again since) is dropped.
        guard question == protectionMemo.asked, asked.0 == to + cc + bcc, asked.1 == sender,
            asked.2 == ownerLock, asked.3 == ownerSign
        else {
            return false
        }
        // A kept draft the protection signs separately from encrypting reopens as it was kept.
        if answer.signsSeparately, ownerSign == nil, let kept = keptKind { answer.signOn = kept == .both }
        if ownerLock == true {
            answer.lockOn = true
            answer.mustAsk = true
        }
        protection = answer
        return true
    }

    /// A protection's screen opened from this message added a key, changed a recipient's key or set
    /// the account up: the protection is asked again, so the message shows it at once.
    public func protectionChanged() async {
        await refreshProtection()
    }

    /// What a keep asks the draft to be kept with. While the protection's answer is unknown what is
    /// kept is left as it is (nil), but a message that answers, forwards or is a protected one asks
    /// for protection from the start. Without the build's protection the engine decides.
    func keptProtect() -> MessageProtect? {
        guard protectionUI != nil else { return nil }
        if hasCalendar { return MessageProtect.none }
        if protectionKnown { return (keepRequirement() ?? SendProtection(protect: .none)).protect }
        let kept = protectionMemo.kept
        if let starting = startingRequirement(), kept == nil || kept == MessageProtect.none {
            return starting.protect
        }
        return kept == nil ? MessageProtect.none : nil
    }

    /// What a send asks the message to be sent with: what Send decided, plain when nothing.
    func sendProtect(_ asked: SendProtection?) -> MessageProtect? {
        guard protectionUI != nil else { return nil }
        return hasCalendar ? MessageProtect.none : asked?.protect ?? MessageProtect.none
    }

    /// How many times Send asks the protection before it takes the answer as unknown.
    static let sendAsks = 3

    /// The message answers, forwards or is a draft of a protected message: it is to be protected
    /// whatever the protection answers, and kept off the server until it can be.
    var protectedFromStart: Bool {
        // Encrypted, opened here or not, counts as protected.
        protectionUI != nil && !hasCalendar && (draftWasProtected || original != nil)
    }

    /// The kind the draft was kept with when it was opened, when it was kept encrypted.
    var keptKind: MessageProtect? { protectionMemo.keptKind }

    /// The kind a draft kept with `protect` was kept encrypted with; nil when not encrypted.
    static func keptKind(_ protect: MessageProtect?) -> MessageProtect? {
        switch protect {
        case .both?, .encrypt?: protect
        case .none?, .sign?, nil: nil
        }
    }

    /// What a message protected from the start is kept with before the protection has answered.
    func startingRequirement() -> SendProtection? {
        guard protectedFromStart, protectionUI != nil, ownerLock != false else { return nil }
        return SendProtection(protect: keptKind ?? .both)
    }

    /// Nothing can be encrypted now: only a message that must ask stops, and may go unencrypted;
    /// signed, when the protection can still sign and signing is on.
    private func unprotectableRequirement(
        _ state: ComposeProtection, choice: ProtectionChoice
    ) throws(ComposeError) -> SendProtection? {
        guard protectionUI != nil, ownerLock != false, state.mustAsk || protectedFromStart else {
            return signedRequirement()
        }
        guard choice == .sendPlain else { throw .protectionUnavailable }
        return SendProtection(protect: signedRequirement() == nil ? .none : .sign, plainChosen: true)
    }

    /// The protection can't encrypt from the account now (nothing at all, or signing only).
    static func cannotEncrypt(_ state: ComposeProtection) -> Bool { !state.canProtect || !state.canEncrypt }

    /// The protection's answer is known, so what is kept with the draft may follow it.
    var protectionKnown: Bool { protectionUI != nil && protection != nil && !hasCalendar }

    /// What a draft kept now asks to be sent with: locked and the owner's say or every recipient has a
    /// key. Never throws and never removes anyone; the question is asked when sending.
    func keepRequirement() -> SendProtection? {
        // A protection that can't encrypt yet keeps only a message protected from the start off the server.
        if let state = protection, Self.cannotEncrypt(state) { return startingRequirement() ?? signedRequirement() }
        guard protectionUI != nil, let state = protection, state.lockOn, !hasCalendar else {
            return signedRequirement()
        }
        let keyed = (to + cc + bcc).allSatisfy { state.recipients[$0.email.lowercased()] == .has
            || state.recipients[$0.email.lowercased()] == .changed }
        guard state.mustAsk || keyed else { return signedRequirement() }
        return SendProtection(protect: Self.lockedKind(state))
    }

    /// Adds what is typed in the recipient lines as addresses; when one is not an address nothing is added.
    func commit(typed: [RecipientList: String]) throws(ComposeError) {
        var added: [RecipientList: [MailAddress]] = [:]
        for list in [RecipientList.to, .cc, .bcc] {
            let (addresses, rest) = RecipientParser.split(typed[list] ?? "")
            if let wrong = rest.first { throw .notAnAddress(wrong) }
            added[list] = addresses
        }
        for list in [RecipientList.to, .cc, .bcc] {
            add(added[list] ?? [], to: list)
        }
    }

    /// Makes what is typed recipients, asks the protection about them, then sends: a recipient not yet
    /// looked up would count as keyless. What was typed stays among the recipients when sending stops
    /// to ask the owner.
    public func send(
        afterLookupOf typed: [RecipientList: String], choice: ProtectionChoice = .none
    ) async throws(ComposeError) {
        guard !isSending else { throw .alreadySending }
        isSending = true
        defer {
            isSending = false
            attachmentsTaken = false
            wakeWaiters()
        }
        await takeBodyToSend()
        let before = (to, cc, bcc)
        try commit(typed: typed)
        var answered = false
        for _ in 0..<Self.sendAsks where !answered {
            answered = await refreshProtection()
        }
        if !answered {
            // No answer for these very recipients: none is known, so the owner is asked. Where a
            // signature needs the recipients' keys, an earlier answer's says nothing of these.
            let needsKey = protection?.signatureNeedsKey ?? false
            var unknown = ComposeProtection(
                lockOn: ownerLock ?? true, mustAsk: true, recipients: [:], canProtect: protection?.canProtect ?? true,
                signOn: ownerSign ?? (needsKey ? false : protection?.signOn ?? false))
            unknown.signatureNeedsKey = needsKey
            protection = unknown
        }
        do throws(ComposeError) {
            try await sendCommitted(choice: choice)
        } catch {
            // The recipients stay as chips only when the owner is asked; else trying again adds nothing twice.
            switch error {
            case .needsProtectionChoice, .protectionUnavailable: break
            default: (to, cc, bcc) = before
            }
            throw error
        }
    }

    /// Sending without encryption would sign it, and a recipient without a key could not read it
    /// signed: the question about sending unencrypted says so.
    public var plainSignedNeedsKeys: Bool {
        guard let state = protection else { return false }
        return state.signOn && state.signatureNeedsKey && state.canProtect
    }

    /// What each recipient's chip shows; empty without a protection.
    public var keyStates: [String: RecipientKey] { protection?.recipients ?? [:] }

    /// The owner turns the lock on or off; a lock the owner turned on asks before sending to someone
    /// who can't receive it. Turned on, the protection is asked again at once: it looks up the keys of
    /// recipients it has none for only for a message that goes encrypted, so their chips show it before
    /// Send. The task is that question.
    @discardableResult
    public func toggleLock() -> Task<Void, Never>? {
        guard var state = protection, !Self.cannotEncrypt(state) else { return nil }
        state.lockOn.toggle()
        state.mustAsk = true
        ownerLock = state.lockOn
        protection = state
        guard state.lockOn else { return nil }
        return Task { await refreshProtection() }
    }

    /// What the line under the subject says, by the rules Send follows (`requirement`); `typed`,
    /// addresses typed but not yet recipients, which Send adds. Nil: no line (no protection, a
    /// calendar invitation, or a message that goes as ordinary mail).
    func protectionNote(typed: [MailAddress] = []) -> ProtectionNote? {
        guard !hasCalendar else { return nil }
        return Self.note(
            protection, recipients: to + cc + bcc + typed, protectedFromStart: protectedFromStart, ownerLock: ownerLock)
    }

    static func note(
        _ state: ComposeProtection?, recipients: [MailAddress], protectedFromStart: Bool, ownerLock: Bool? = nil
    ) -> ProtectionNote? {
        guard let state else { return nil }
        let keys = recipients.map { state.recipients[$0.email.lowercased()] }
        let keyless = keys.contains { $0 == RecipientKey.none }
        // Wherever it goes signed and unencrypted, someone without a key may get it as an attachment.
        let signedToKeyless: ProtectionNote? =
            keyless && state.signOn && state.signatureNeedsKey && state.canProtect ? .signedToKeyless : nil
        guard !cannotEncrypt(state) else {
            // Send stops here (`unprotectableRequirement`): the line says so before it does.
            let stops = ownerLock != false && (state.mustAsk || protectedFromStart)
            return stops ? .cannotProtect : signedToKeyless
        }
        guard state.lockOn else { return signedToKeyless }
        let unknown = keys.contains { $0 == nil || $0 == .looking }
        if keyless, state.mustAsk { return .notEveryone }
        if unknown { return .checking }
        // Without the question the lock is a wish only: the message goes as it is.
        if keyless { return signedToKeyless }
        return keys.contains { $0 == .changed } ? .keyChanged : .encrypted
    }

    /// What the message asks to be sent with, or the question the owner must answer first. Recipients
    /// the owner chose to leave out are taken off the message. Wherever it goes unencrypted, it goes
    /// signed when signing is on.
    func requirement(choice: ProtectionChoice) throws(ComposeError) -> SendProtection? {
        if let state = protection, Self.cannotEncrypt(state), !hasCalendar {
            return try unprotectableRequirement(state, choice: choice)
        }
        guard protectionUI != nil, let state = protection, state.lockOn, !hasCalendar else {
            return signedRequirement()
        }
        let missing = Self.missingKeys(to + cc + bcc, in: state)
        var plain = false
        if !missing.isEmpty {
            // Without the question the lock is a wish only: the message goes as it is.
            guard state.mustAsk else { return signedRequirement() }
            switch choice {
            case .none: throw .needsProtectionChoice(missing: missing)
            case .sendPlain: plain = true
            case .removeKeyless:
                let gone = Set(missing.map { $0.email.lowercased() })
                to.removeAll { gone.contains($0.email.lowercased()) }
                cc.removeAll { gone.contains($0.email.lowercased()) }
                bcc.removeAll { gone.contains($0.email.lowercased()) }
                guard !(to + cc + bcc).isEmpty else { throw .noRecipients }
            }
        }
        if plain {
            return SendProtection(protect: state.signOn ? .sign : .none, plainChosen: true)
        }
        return SendProtection(protect: Self.lockedKind(state))
    }

    /// What a locked message is made: encrypted and signed, or (when signing is the owner's own toggle
    /// and it is off) encrypted only.
    static func lockedKind(_ state: ComposeProtection) -> MessageProtect {
        state.signsSeparately && !state.signOn ? .encrypt : .both
    }

    /// The recipients without a known key (looked up, or not yet), each once.
    static func missingKeys(_ addresses: [MailAddress], in state: ComposeProtection) -> [MailAddress] {
        var seen = Set<String>()
        return addresses.filter { address in
            let key = address.email.lowercased()
            switch state.recipients[key] {
            case .has?, .changed?: return false
            case .looking?, RecipientKey.none?, nil: return seen.insert(key).inserted
            }
        }
    }

    /// Signed, not encrypted: while signing is on and the account can protect; nil otherwise.
    func signedRequirement() -> SendProtection? {
        guard protectionUI != nil, let state = protection, state.canProtect, state.signOn, !hasCalendar else {
            return nil
        }
        return SendProtection(protect: .sign)
    }

    /// A draft kept locked is locked again (and unsigned again, when it was kept encrypted only).
    func restoreKeptChoices(_ kept: MessageProtect?) {
        guard !hasCalendar else { return }
        switch kept {
        case .both?: ownerLock = true
        case .encrypt?: (ownerLock, ownerSign) = (true, false)
        // Signed is the owner's word: signing may not start on for these recipients by itself.
        case .sign?: ownerSign = true
        case .none?, nil: break
        }
    }

    /// The owner turns signing on or off for this message.
    public func toggleSign() {
        guard var state = protection else { return }
        state.signOn.toggle()
        ownerSign = state.signOn
        protection = state
    }
}
