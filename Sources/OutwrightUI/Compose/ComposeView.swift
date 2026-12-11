// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// The compose sheet: ✕, the sending account and send; To (Cc and Bcc behind the chevron),
/// Subject, the body, and a toolbar over the keyboard.
struct ComposeView: View {
    let app: AppModel
    @State private var model: ComposeModel
    @State private var showsCopies = false
    @State private var typed = TypedRecipients()
    @State private var failure: ComposeError?
    /// Recipients who can't receive a protected message: the owner is asked what to do.
    @State private var choosing: [MailAddress] = []
    /// Sending stopped because the message can't be protected from the account yet.
    @State private var unprotectable = false
    /// The recipients a key is being added for.
    @State private var addingKeys: [MailAddress] = []
    /// The account is being set up to encrypt.
    @State private var settingUp = false
    /// The recipient whose changed key is being looked at.
    @State private var personKey: String?
    /// ✕ with changes: Delete draft, Save draft or Cancel.
    @State private var askingClose = false
    /// Delete draft was refused: the message stays open and says why.
    @State private var deleteFailure: ComposeError?
    /// Where the sending account is set up to encrypt, asked once per account; nil: nothing to set up.
    @State private var setup: AnyView?
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The folded line was tapped: the fields show, and the subject takes the keyboard once it is there.
    @State private var unfolds = false
    /// The height the fields need; nil until they are first laid out.
    @State private var fieldsHeight: CGFloat?
    @ScaledMetric(relativeTo: .title3) private var chevronBox: CGFloat = 44
    /// The editor could not be shown (its page kept ending): the body is kept as last written.
    @State private var editorUnavailable = false

    enum Field: Hashable {
        case to, cc, bcc, subject
    }

    init(app: AppModel, model: ComposeModel) {
        self.app = app
        _model = State(initialValue: model)
    }

    var body: some View {
        VStack(spacing: 0) {
            header.onChange(of: focus) { _, field in if field != nil { unfolds = false } }
            Divider()
            if foldsFields {
                FoldedFields(recipients: model.to + model.cc + model.bcc, subject: model.subject) { unfold() }
                Divider()
            } else if app.capabilities.windows {
                // A window has the room: the fields at their own height in one pass, never measured in a
                // scroll view first and laid out again as a phone's are.
                VStack(spacing: 0) { fields }
                    .layoutPriority(1)
            } else {
                // The fields scroll when they don't fit, as on a phone on its side with the keyboard up: a
                // column taller than the space left would be pushed up, the header off the screen's top.
                ScrollView {
                    VStack(spacing: 0) { fields }
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { fieldsHeight = $0 })
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: fieldsHeight)
                // The fields take the height they need before the text does.
                .layoutPriority(1)
            }
            if let gone = model.fromGone {
                FromGoneRow(address: gone)
                Divider()
            }
            if model.originalNotQuoted {
                NotQuotedRow()
                Divider()
            }
            if model.signatureNotChanged {
                SignatureNotChangedRow()
                Divider()
            }
            if let note = model.protectionNote(typed: typedAddresses) {
                ProtectionNoteRow(note: note, setUp: setUp)
                Divider()
            }
            if let notice = model.protection?.notice, !model.hasCalendar {
                ProtectionNoticeRow(text: notice)
                Divider()
            }
            // The suggestions cover the text while a recipient is typed: the editor stays, so its page,
            // caret and undo are there when the owner comes back to it.
            editor
                .overlay {
                    if let suggestions = currentSuggestions, !suggestions.isEmpty {
                        SuggestionList(suggestions: suggestions) { add($0) }
                            .background(Theme.background)
                    }
                }
        }
        .background(Theme.background)
        // Kept on close or for Quit, also after a Quit stayed. #240 text: draft still being kept
        .overlay { WaitIndicator(model.isClosing || model.isKeepingForQuit) }
        .safeAreaInset(edge: .bottom) {
            if layout == .toolbarBelow {
                toolbar
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
        }
        .modifier(DropsFiles(enabled: app.capabilities.windows, model: model))
        // A message with recipients opens writing in the body, at the top, above the signature.
        .onAppear { if model.to.isEmpty { focus = .to } else { model.focusBody() } }
        .task(id: model.sender) { setup = model.accountSetup }
        .askingAboutProtection(
            model: model, app: app,
            questions: ProtectionQuestions(
                choosing: $choosing, unprotectable: $unprotectable, addingKeys: $addingKeys, settingUp: $settingUp,
                personKey: $personKey, setup: setup),
            send: send)
        .closesForQuit($askingClose)
        .confirmationDialog(Text(ui: "Keep this draft?"), isPresented: $askingClose, titleVisibility: .hidden) {
            Button(role: .destructive) {
                Task {
                    do throws(ComposeError) {
                        try await model.discardDraft()
                        dismiss()
                    } catch {
                        deleteFailure = error
                    }
                }
            } label: {
                Text(ui: "Delete draft")
            }
            Button { closeSheet() } label: { Text(ui: "Save draft") }
            Button(role: .cancel) {} label: { Text(ui: "Cancel") }
        }
        // Swiping the sheet away would skip the question below when the draft can't be kept; while the
        // message is being sent or kept it leaves as ✕ does, and `composeGone` says what then fails.
        .interactiveDismissDisabled(model.hasChanges && !model.isFinished && !model.leavesAtOnce)
        .onDisappear { app.composeGone(model) }
        .closesForQuit($model.keepFailure)
        .alert(
            Text(ui: "The draft was not kept"), isPresented: Binding(presenting: $model.keepFailure),
            presenting: model.keepFailure
        ) { _ in
            Button(role: .destructive) {
                model.keepFailure = nil
                model.discard()
                dismiss()
            } label: {
                Text(ui: "Discard")
            }
            Button(role: .cancel) { model.keepFailure = nil } label: { Text(ui: "Keep writing") }
        } message: { error in
            Text(ui: Self.explanation(error))
        }
        .closesForQuit($deleteFailure)
        .alert(
            Text(ui: "The draft was not deleted"), isPresented: Binding(presenting: $deleteFailure),
            presenting: deleteFailure
        ) { _ in
            Button { deleteFailure = nil } label: { Text(ui: "OK") }
        } message: { error in
            Text(ui: Self.explanation(error))
        }
        .closesForQuit($failure)
        .alert(
            Text(ui: "The message was not sent"), isPresented: Binding(presenting: $failure), presenting: failure
        ) { _ in
            Button { failure = nil } label: { Text(ui: "OK") }
        } message: { error in
            Text(ui: Self.explanation(error))
        }
    }

    // MARK: - Parts

    private var header: some View {
        EditorHeader(
            close: { closeTapped() }, confirm: { send() }, confirmEnabled: canSend && !model.isSending,
            confirmSymbol: Icons.send, confirmLabel: "Send", compact: layout == .toolbarInHeader,
            middle: {
                FromMenu(model: model)
                if layout == .toolbarInHeader {
                    toolbar
                }
            }
        )
    }

    private var toolbar: some View {
        ComposeToolbar(model: model, setUp: setUp, cameraOffered: app.capabilities.camera)
            // The row has to fit the phone's width: symbols and buttons stop growing together here.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    /// Where the toolbar goes: over the keyboard, or in the header on a phone on its side.
    private var layout: ComposeLayout { ComposeLayout.of(height: verticalSizeClass) }

    /// To, Cc and Bcc, and the subject.
    @ViewBuilder private var fields: some View {
        RecipientField(
            label: "To:", addresses: $model.to, typing: typing(.to), focus: $focus, field: .to, keys: model.keyStates,
            showKey: showKey, add: { model.add($0, to: .to) }, next: { focus = showsCopyLines ? .cc : .subject },
            acceptsDrops: app.capabilities.windows,
            trailing: {
                Button {
                    withAnimation(.snappy) { showsCopies.toggle() }
                } label: {
                    Image(systemName: Icons.unfolded)
                        .rotationEffect(.degrees(showsCopies ? 180 : 0))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(width: chevronBox, height: chevronBox)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(ui: "Cc and Bcc"))
            }
        )
        if showsCopyLines {
            Divider()
            RecipientField(
                label: "Cc:", addresses: $model.cc, typing: typing(.cc), focus: $focus, field: .cc,
                keys: model.keyStates, showKey: showKey, add: { model.add($0, to: .cc) }, next: { focus = .bcc },
                acceptsDrops: app.capabilities.windows, trailing: { EmptyView() })
            Divider()
            RecipientField(
                label: "Bcc:", addresses: $model.bcc, typing: typing(.bcc), focus: $focus, field: .bcc,
                keys: model.keyStates, showKey: showKey, add: { model.add($0, to: .bcc) }, next: { focus = .subject },
                acceptsDrops: app.capabilities.windows, trailing: { EmptyView() })
        }
        Divider()
        subjectRow
            .onAppear { if unfolds { focus = .subject } }
        Divider()
    }

    private var subjectRow: some View {
        HStack(spacing: 6) {
            Text(ui: "Subject:")
                .foregroundStyle(Theme.secondaryText)
                // The label keeps its word; the field takes what is left.
                .fixedSize()
            TextField(text: $model.subject) { EmptyView() }
                .focused($focus, equals: .subject)
                .accessibilityIdentifier("compose.subject")
                .submitLabel(.next)
                .onSubmit {
                    focus = nil
                    model.focusBody()
                }
        }
        .font(.body)
        .padding(.horizontal, 20)
        .frame(minHeight: 50)
    }

    private var editor: some View {
        VStack(spacing: 0) {
            if !model.chips.isEmpty {
                AttachmentChips(model: model)
            }
            if editorUnavailable {
                // swiftlint:disable:next line_length
                Text(ui: "Writing isn't available right now. What you wrote is kept: close the message to save it as a draft.")
                    .foregroundStyle(Theme.secondaryText)
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ComposeText(model: model, focus: $focus) { editorUnavailable = true }
                    .accessibilityIdentifier("compose.body")
                // The editor holds out for a few lines on its own; on a phone on its side with the keyboard
                // up and a field holding it there isn't room for them, and the text gives way to the fields.
                .frame(minHeight: givesWay ? 0 : 120, maxHeight: .infinity)
            }
            if let quote = model.quoted {
                QuotedOriginalView(quote: quote)
            }
        }
    }
}

extension ComposeView {
    // MARK: - Behaviour

    /// The addresses typed in the recipient lines that are not yet recipients.
    private var typedAddresses: [MailAddress] { typed.addresses }

    private func typing(_ field: Field) -> Binding<String> {
        Binding { typed[field] ?? "" } set: { typed[field] = $0 }
    }

    private var canSend: Bool {
        typed.canSend(hasRecipients: !(model.to + model.cc + model.bcc).isEmpty)
    }

    private var currentSuggestions: [MailAddress]? {
        typed.query(in: focus).map { model.suggestions(for: $0) }
    }

    private func add(_ address: MailAddress) {
        switch focus {
        case .cc: model.add([address], to: .cc)
        case .bcc: model.add([address], to: .bcc)
        default: model.add([address], to: .to)
        }
        if let focus { typed[focus] = "" }
    }

    /// Cc and Bcc show: opened with the chevron, or holding someone.
    private var showsCopyLines: Bool {
        showsCopies || !model.cc.isEmpty || !model.bcc.isEmpty
    }

    /// ✕: closes at once when nothing changed, else asks whether to delete or save the draft; what
    /// was typed since the editor last reported counts. While the message is being sent or kept it
    /// leaves at once: `composeGone` waits for that and says what fails.
    private func closeTapped() {
        guard !model.leavesAtOnce else {
            dismiss()
            return
        }
        Task {
            await model.readEditor()
            switch model.closeChoice {
            case .close: closeSheet()
            case .ask: askingClose = true
            }
        }
    }

    /// Keeps the draft and closes; when it can't be kept the sheet stays and asks.
    private func closeSheet() {
        Task { if await model.closeAsked() { dismiss() } }
    }

    /// Opens where the account is set up to encrypt; nil when the build has nothing to set up.
    private var setUp: (() -> Void)? {
        setup == nil ? nil : { settingUp = true }
    }

    /// Opens a recipient's key from their chip; nil without a protection.
    private var showKey: ((String) -> Void)? {
        guard model.protectionUI != nil else { return nil }
        return { personKey = $0 }
    }

    /// What is still typed in each recipient line.
    private var typedLines: [RecipientList: String] { typed.recipientLines }

    private func send(choice: ProtectionChoice = .none) {
        choosing = []
        let lines = typedLines
        Task {
            do throws(ComposeError) {
                // What is still typed in a line goes too; anything in it that isn't an address stops the send.
                if model.protectionUI == nil {
                    try await model.send(typed: lines, choice: choice)
                } else {
                    try await model.send(afterLookupOf: lines, choice: choice)
                }
                typed = TypedRecipients()
                dismiss()
                await app.sent(from: model.from)
            } catch {
                if case .needsProtectionChoice(let missing) = error {
                    typed = TypedRecipients()
                    choosing = missing
                } else if error == .protectionUnavailable {
                    typed = TypedRecipients()
                    unprotectable = true
                } else if error != .alreadySending {
                    failure = error
                }
            }
        }
    }

    /// On a phone lying on its side the keyboard leaves little height: while the text is written, the
    /// recipients and subject fold into one line, which unfolds them when tapped.
    fileprivate var foldsFields: Bool {
        ComposeLayout.foldsFields(height: verticalSizeClass, writing: writing, unfolded: unfolds)
    }

    /// The text gives way to the fields while it isn't written in.
    fileprivate var givesWay: Bool { !writing }

    /// The body is being written in: the editor has the focus, no field has.
    fileprivate var writing: Bool { model.isWriting && focus == nil }

    /// Shows the fields, then moves the keyboard to the subject: a field can only take it once it is shown.
    fileprivate func unfold() {
        unfolds = true
    }
}
