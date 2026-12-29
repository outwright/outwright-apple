// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import Observation
public import OutwrightClient

/// An account a message can be written from, as the From menu shows it.
public struct ComposeAccount: Sendable, Equatable, Identifiable {
    /// The engine's id.
    public var id: String
    /// The name its mail goes out under.
    public var name: String
    public var email: String
    public var colorIndex: Int
    /// What the account is called, and the letters on its badge.
    public var accountName: String
    public var initials: String
    /// The extra addresses the account sends from, beside `email`.
    public var senders: [EngineSender]

    public init(
        id: String, name: String, email: String, colorIndex: Int = 0, accountName: String = "", initials: String = "",
        senders: [EngineSender] = []
    ) {
        self.accountName = accountName
        self.id = id
        self.name = name
        self.email = email
        self.colorIndex = colorIndex
        self.initials = initials
        self.senders = senders
    }
}

/// An address a message can go out from: an account, and one of its extra addresses ("" for the
/// account's own).
public struct ComposeSender: Sendable, Hashable, Identifiable {
    public var account: String
    public var address: String

    public init(account: String, address: String = "") {
        self.account = account
        self.address = address
    }

    public var id: String { account + "|" + address.lowercased() }
}

/// A message being written: new, a reply, a forward or a draft opened again. The engine starts it
/// (`mail.compose`: the recipients, the quote, the signature) and keeps it: closing it keeps it in
/// the account's Drafts when something changed, and sending queues it for the server, each through
/// `mail.write` with the message as the owner made it.
@Observable @MainActor
public final class ComposeModel {
    public static let maxAttachmentBytes = 25 << 20
    /// The cap this model holds attachments to: `maxAttachmentBytes`, lower only in a test.
    @ObservationIgnored var attachmentLimit = ComposeModel.maxAttachmentBytes

    /// What is being written, for the sheet's title.
    public enum Purpose: Sendable, Equatable {
        case new, reply, forward
    }

    /// The engine's id of the account it is sent from. Choosing another account sends from its own
    /// address.
    public var from: String {
        didSet {
            guard from != oldValue else { return }
            readPeople()
            guard !isChoosing else { return }
            let old = ComposeSender(account: oldValue, address: fromAddress)
            isChoosing = true
            fromAddress = ""
            isChoosing = false
            swapSignature(from: old)
        }
    }
    /// The account's extra address it goes out from; "" for the account's own.
    public internal(set) var fromAddress = ""
    public var to: [MailAddress] = []
    public var cc: [MailAddress] = []
    public var bcc: [MailAddress] = []
    public var subject = ""
    /// The owner's part as HTML: as the editor last reported it, or as the message started. Not
    /// observed: it changes with every report while the owner types, and the screen draws none of it.
    @ObservationIgnored public internal(set) var bodyHTML = ""
    /// The body is not as it started or was last kept (told at the first keystroke, before its report).
    var bodyChanged = false
    /// The body as it started or was last kept.
    @ObservationIgnored var keptBody = ""
    /// The content ids the body names now, normalised, as last reported.
    @ObservationIgnored var namedIDs = Set<String>()
    /// Every content id the body has named (as it started, a picture put in, a report): such a
    /// picture shows in the text, so it is no chip, and it goes only while the body still names it.
    var seenIDs = Set<String>()
    /// What the editor could not add of a paste, a drop or a picture fetched; the toolbar says it.
    public internal(set) var editorFailures = AttachFailures()
    /// The body has held a signature in its marked place (from the start, or added by a choice of
    /// sender): one the owner removed is not put back.
    @ObservationIgnored var hadSignature = false
    /// The body holds text other than white space, or a picture, as the editor last said.
    public internal(set) var hasContent = false
    /// The formatting where the editor's selection is, for the formatting bar.
    var selection = EditorSelection()
    /// The bar's link is asked for (by its button, or the Mac's Format menu): the toolbar's alert shows
    /// while it is set.
    var linkAsked = false
    /// The owner is writing in the body (the editor has the focus).
    var isWriting = false
    public var attachments: [MailAttachmentData] = []
    /// The message a reply or forward answers, under the editor; nil for a new message.
    public internal(set) var quoted: ComposeQuote?
    /// What of the message answered or forwarded didn't fit under the attachment limit; the sheet says so.
    public internal(set) var leftOut = AttachFailures()
    /// The engine's id of the draft this message is kept in, once it has one.
    public internal(set) var draftID: String?
    /// Sent or closed: nothing more is saved.
    public internal(set) var isFinished = false
    /// The engine took the message to send.
    public internal(set) var isSent = false
    /// Seconds a send waits in the engine before it goes, for Undo (Settings › Undo send); 0 for none.
    public var sendHold = 0
    /// The send the engine holds for Undo, once Send was taken with a hold; nil otherwise.
    public internal(set) var held: HeldSend?
    /// The message is being kept on close (✕'s Save draft, or the sheet gone): the sheet shows it.
    public internal(set) var isClosing = false
    /// The keeps for the Mac's Quit under way, which it waits for (and may stay over).
    var keepsForQuit = 0
    /// What is written is being kept for the Mac's Quit.
    public var isKeepingForQuit: Bool { keepsForQuit > 0 }
    /// The signature of the sender chosen last could not be had: the one before stays in the body,
    /// and the sheet says so.
    public internal(set) var signatureNotChanged = false
    /// The draft could not be kept on close or on the way to the background; the sheet asks.
    public var keepFailure: ComposeError?
    /// What the build's protection says of this message and its recipients; nil: nothing to show.
    public var protection: ComposeProtection?
    /// A reply whose original couldn't be loaded: it opens without the quote, and the sheet says so.
    public internal(set) var originalNotQuoted = false
    /// The address the draft was kept from when the account no longer has it; nil once the owner
    /// picks an address.
    public internal(set) var fromGone: String?
    /// A send is waiting for the protection's answer about its recipients; another is not started.
    public internal(set) var isSending = false
    /// Files picked and still being read: a send waits for them.
    public internal(set) var attachmentsBeingRead = 0 {
        didSet { wakeWaiters() }
    }
    /// A send has taken the attachments as they are: a file read after it is not added.
    @ObservationIgnored var attachmentsTaken = false
    /// Who waits for the send to end or for the files being read.
    @ObservationIgnored var waiters: [CheckedContinuation<Void, Never>] = []

    public let accounts: [ComposeAccount]
    public internal(set) var purpose: Purpose = .new
    @ObservationIgnored let client: EngineClient
    @ObservationIgnored let locale: Locale
    @ObservationIgnored let fixedProtectionUI: (any ProtectionUI)?
    @ObservationIgnored let protectionScreens: [any ProtectionUI]
    /// The account as the build's protection screens take it (their extension point is on the
    /// model's types until the closed screens move onto the engine).
    @ObservationIgnored let protectionAccount: @MainActor (String) -> EngineAccount?
    /// What is written, and the message it starts from: the first keep writes it so, every later
    /// one writes the draft kept again.
    @ObservationIgnored var startKind: ComposeKind = .new
    @ObservationIgnored var startID: String?
    /// What the message answers was opened with, for the protection to follow it.
    @ObservationIgnored var original: OriginalProtection?
    /// The owner's own choice of the lock (nil: not chosen).
    @ObservationIgnored var ownerLock: Bool?
    /// The owner's own choice of signing for this message (nil: the account's).
    @ObservationIgnored var ownerSign: Bool?
    /// A draft the server held protected, opened decrypted: kept protected like an answer to such mail.
    @ObservationIgnored var draftWasProtected = false
    @ObservationIgnored var protectionMemo = ProtectionMemo()
    /// The message carries a calendar part (a reply to an invitation): it is never protected.
    @ObservationIgnored var hasCalendar = false
    /// Each sender's signature as HTML, as the engine puts it in its marked place, by sender.
    @ObservationIgnored var signatures: [ComposeSender: String] = [:]
    /// The sender whose signature is in the body now: a swap that could not be made leaves it.
    @ObservationIgnored var signatureIn: ComposeSender?
    /// A choice of sender is under way: `from`'s own reaction waits.
    @ObservationIgnored var isChoosing = false
    @ObservationIgnored var isStarting = true
    /// The owner's part as the message started: what goes while nothing was edited.
    @ObservationIgnored var startHTML = ""
    /// The start's text when it had no HTML: a body not edited goes back as this text, as it came.
    @ObservationIgnored var startText: String?
    /// A change was reported by the editor since the message started.
    @ObservationIgnored var edited = false
    /// The body as last reported, read by the editor when it is made again, unobserved.
    @ObservationIgnored var editorHTML = ""
    /// Pictures from the web show in the editor (the start's sender is allowed, or the message is
    /// the owner's own).
    @ObservationIgnored var remotePictures = false
    /// The editor the body is written in, once the screen has made it.
    @ObservationIgnored weak var editor: (any ComposeEditing)?
    /// The editor's last reading as it went (its window closed): what a close after it keeps.
    @ObservationIgnored var partingRead: Task<EditorChange?, Never>?
    /// The body was to take the focus before the editor was there: it does once it is.
    @ObservationIgnored var focusOnAttach = false
    @ObservationIgnored var snapshot: Snapshot?
    /// The people the owner knows, for the recipient suggestions.
    @ObservationIgnored var people: [MailAddress] = []
    /// The writes under way, the last of them: each waits for the one before, so a message is
    /// kept in one draft however its keeps overlap.
    @ObservationIgnored var lastWrite: Task<Void, Never>?
    /// A new message's write or a send the engine did not answer: it may have made the draft or sent
    /// it, so nothing more is written from this sheet.
    @ObservationIgnored var writeUnconfirmed = false
    /// The signature being fetched for an account just chosen.
    @ObservationIgnored var signatureSwap: Task<Void, Never>?
    /// The close under way: a second close (the sheet gone while ✕ keeps it) waits for it.
    @ObservationIgnored var closing: Task<Result<Void, ComposeError>, Never>?
    /// The people being read for the suggestions, after the sheet shows.
    @ObservationIgnored var peopleRead: Task<Void, Never>?

    /// A model for what the engine started (`ComposeModel.start` asks it); `from` is the account
    /// it is written from, `files` the bytes of the files it starts with.
    init(
        start: ComposeStart, kind: ComposeKind, startID: String?, from: String, client: EngineClient,
        accounts: [ComposeAccount], locale: Locale = .current, protectionUI: (any ProtectionUI)? = nil,
        protectionScreens: [any ProtectionUI] = [],
        protectionAccount: @escaping @MainActor (String) -> EngineAccount? = { _ in nil },
        files: [MailAttachmentData] = [], attachmentLimit: Int = ComposeModel.maxAttachmentBytes
    ) {
        self.attachmentLimit = attachmentLimit
        self.client = client
        self.accounts = accounts
        self.locale = locale
        fixedProtectionUI = protectionUI
        self.protectionScreens = protectionScreens
        self.protectionAccount = protectionAccount
        self.from = from
        if let chosen = start.from?.email, let account = accounts.first(where: { $0.id == from }),
            let extra = account.senders.first(where: { $0.address.caseInsensitiveCompare(chosen) == .orderedSame }) {
            fromAddress = extra.address
        }
        startKind = kind
        self.startID = startID
        signatures[ComposeSender(account: from, address: fromAddress)] = Self.signature(of: start)
        signatureIn = ComposeSender(account: from, address: fromAddress)
        to = start.to
        cc = start.cc
        bcc = start.bcc
        subject = start.subject
        quoted = start.quote
        originalNotQuoted = start.unquoted
        fromGone = start.fromGone
        hasCalendar = start.calendar
        attachments = files
        leftOut.tooLarge = start.leftOut
        original = start.original
        switch kind {
        case .new: purpose = .new
        case .reply, .replyAll: purpose = .reply
        case .forward: purpose = .forward
        case .draft:
            purpose = start.reply ? .reply : .new
            draftID = startID
        }
        // Every start is the engine's HTML (or its text made into lines), the signature in it.
        startText = start.html == nil ? start.text : nil
        startHTML = start.html ?? Self.html(fromText: start.text)
        startBody(text: start.text)
        remotePictures = start.remotePictures
        if kind == .draft {
            protectionMemo.keptKind = Self.keptKind(start.protect)
            protectionMemo.kept = start.protect
            // A draft kept locked, or held protected by the server, is locked again and asks before sending.
            if start.original == .decrypted, !hasCalendar {
                draftWasProtected = true
                ownerLock = true
            }
            restoreKeptChoices(start.protect)
        }
        snapshot = current
        isStarting = false
    }

    public var account: ComposeAccount? { accounts.first { $0.id == from } }

    /// The address it goes out from now.
    public var sender: ComposeSender { ComposeSender(account: from, address: fromAddress) }

    /// Every address it can go out from: each account's own, then its extra ones.
    public var senders: [ComposeSender] {
        accounts.flatMap { account in
            [ComposeSender(account: account.id)]
                + account.senders.map { ComposeSender(account: account.id, address: $0.address) }
        }
    }

    /// The address chosen in the From menu: its signature takes the place of the last one's.
    public func choose(_ chosen: ComposeSender) {
        let old = sender
        // The same sender again tries its signature again when it could not be had.
        guard chosen != old || signatureNotChanged else { return }
        isChoosing = true
        from = chosen.account
        fromAddress = chosen.address
        fromGone = nil
        isChoosing = false
        swapSignature(from: old)
    }

    /// The email address it goes out from: the extra one chosen, else the account's own.
    var senderEmail: String? { fromAddress.isEmpty ? account?.email : fromAddress }

    // MARK: - Closing and sending

    /// File › Save: kept now, as `keep`, and its failure handed back; nothing while a send is under way.
    func keepNow() async -> ComposeError? {
        guard !isSending else { return nil }
        do throws(ComposeError) {
            try await keep()
            return nil
        } catch {
            return error
        }
    }

    /// Keeps the message in Drafts and queues it for the server, and stays open (the app is going to
    /// the background). Closing it later saves it again only when it changed meanwhile.
    public func keep() async throws(ComposeError) {
        guard !isFinished else { return }
        await readEditor()
        guard hasChanges else { return }
        let kept = current
        let body = bodyHTML
        let wasChanged = bodyChanged
        bodyChanged = false
        do throws(ComposeError) {
            _ = try await write(send: false)
        } catch {
            if wasChanged { bodyChanged = true }
            throw error
        }
        snapshot = kept
        keptBody = body
        // What the owner wrote during the write still counts.
        if bodyHTML != body, !bodyChanged { bodyChanged = true }
    }

    /// Keeps the message as a draft and queues it to be sent from the account's own address.
    /// `typed` is what is still in each recipient line, not yet made an address: every entry in it
    /// (split at commas and semicolons) is added, and when one is not an address nothing is sent.
    /// `choice` is the owner's answer to `needsProtectionChoice`. When the engine asks for the
    /// owner's word (`owner_choice`), it throws `needsProtectionChoice` and the draft stays as it was.
    public func send(
        typed: [RecipientList: String] = [:], choice: ProtectionChoice = .none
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
        do throws(ComposeError) {
            try await sendCommitted(choice: choice)
        } catch {
            // Not sent: the typed lines stay as they were, so trying again doesn't add them twice;
            // stopped to ask the owner, what was typed stays among the recipients, as the sheet
            // clears it to ask, and the answer sends to it too.
            switch error {
            case .needsProtectionChoice, .protectionUnavailable: break
            default: (to, cc, bcc) = before
            }
            throw error
        }
    }

    /// Before a send: files still being read go with it, and so does what was typed since the editor
    /// last reported; no file is added after (`attachmentsTaken`, which the send clears when done).
    func takeBodyToSend() async {
        await waitUntil { attachmentsBeingRead == 0 }
        await readEditor()
        attachmentsTaken = true
    }

    /// Sends the message with its recipients as they are; what the owner asked of protection goes with it.
    func sendCommitted(choice: ProtectionChoice) async throws(ComposeError) {
        guard !(to + cc + bcc).isEmpty else { throw .noRecipients }
        let asked = try requirement(choice: choice)
        _ = try await write(send: true, asked: asked, chosen: choice == .sendPlain || ownerLock == false)
        isSent = true
        isFinished = true
    }

    /// Each address once, ignoring case.
    static func once(_ addresses: [MailAddress]) -> [MailAddress] {
        var seen = Set<String>()
        return addresses.filter { seen.insert($0.email.lowercased()).inserted }
    }
}
