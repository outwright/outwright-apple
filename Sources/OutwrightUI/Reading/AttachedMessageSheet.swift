// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// A message attached to another, shown as a message: who it is from and to, when, its body in the
/// locked web view (nothing from elsewhere fetched) or as text, and its own attachments, which
/// open the same way. Read only: it is in no folder.
struct AttachedMessageSheet: View {
    let source: AttachmentSource
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var model: AttachedMessageModel?
    @State private var height: CGFloat = 400
    @State private var webUnavailable = false
    @State private var linkToConfirm: LinkTarget?
    /// The file shared when it could not be read as a message, removed when the sheet closes.
    @State private var files = AttachmentFileScope()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let message = model?.message, let content = model?.content {
                        header(message, content)
                        messageBody(content)
                        let files = content.files
                        if !files.isEmpty {
                            AttachmentList(message: message.id, attachments: files)
                        }
                    } else if model?.failed == true {
                        if let file = model?.file {
                            OpensElsewhere(attachment: file, files: files)
                        } else {
                            Text(ui: "This attachment couldn't be loaded. Try again.")
                                .foregroundStyle(Theme.secondaryText)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(Text(verbatim: model?.message?.subject.withoutBidiControls ?? ""))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text(ui: "Done") }
                }
            }
        }
        .onDisappear { files.close() }
        .sheet(item: $linkToConfirm) { LinkConfirmation(url: $0.url, phishing: $0.phishing).sheetSize(.card) }
        .task(id: source) {
            guard let app else { return }
            let opened = AttachedMessageModel(app: app, message: source.message, index: source.index)
            model = opened
            await opened.open()
        }
    }

    private func header(_ message: MailMessage, _ content: MessageContent) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: message.subject.withoutBidiControls)
                .font(.title3.bold())
                .textSelection(.enabled)
            line(Text(ui: "From"), [message.from])
            line(Text(ui: "To"), content.to)
            if !content.cc.isEmpty { line(Text(ui: "Cc"), content.cc) }
            // A message without a date (a saved draft) shows none.
            if message.date.timeIntervalSince1970 > 0 { date(message.date) }
        }
    }

    private func date(_ date: Date) -> some View {
        LabeledContent {
                Text(date.formatted(date: .complete, time: .shortened))
            } label: {
                Text(ui: "Date")
            }
            .font(.footnote)
            .foregroundStyle(Theme.secondaryText)
    }

    private func line(_ label: Text, _ addresses: [MailAddress]) -> some View {
        LabeledContent {
            let shown = addresses.prefix(50).map { MessageDetails.format($0).withoutBidiControls }
            Text(verbatim: shown.joined(separator: ", "))
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        } label: {
            label
        }
        .font(.footnote)
        .foregroundStyle(Theme.secondaryText)
    }

    @ViewBuilder private func messageBody(_ content: MessageContent) -> some View {
        if let html = content.html, !webUnavailable {
            LockedWebView(
                html: html, source: content.source, pictures: content.pictures, allowRemote: false,
                dark: colorScheme == .dark, adaptsColors: true, height: $height,
                onLink: { linkToConfirm = LinkTarget(url: $0, phishing: content.phishing) },
                onUnavailable: { webUnavailable = true }
            )
            .id(colorScheme)
            .frame(height: height)
        } else {
            Text(verbatim: content.text ?? "")
                .textSelection(.enabled)
        }
    }
}
