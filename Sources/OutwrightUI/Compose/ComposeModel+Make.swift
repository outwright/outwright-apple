// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient

extension ComposeModel {
    /// The model for the request, as the engine starts the message (`mail.compose`: a reply's
    /// recipients and quote, a forward's files, a draft as it was kept, the account's signature).
    /// `accountInView` is the account whose folder is on screen (nil in All accounts, where
    /// `defaultAccount` from Settings is who a new message is from); every id is the engine's.
    /// A forward or draft whose message can't be had (not fetched, or its files not read) is nil:
    /// compose never opens a cut copy; a reply whose original can't be had opens without the quote.
    public static func start(
        request: ComposeRequest, client: EngineClient, accounts: [ComposeAccount], accountInView: String? = nil,
        defaultAccount: String? = nil, locale: Locale = .current, protectionUI: (any ProtectionUI)? = nil,
        protectionScreens: [any ProtectionUI] = [],
        protectionAccount: @escaping @MainActor (String) -> EngineAccount? = { _ in nil },
        attachmentLimit: Int = ComposeModel.maxAttachmentBytes
    ) async -> ComposeModel? {
        let fallback = accounts.first { $0.id == accountInView }?.id ?? accounts.first { $0.id == defaultAccount }?.id
            ?? accounts.first?.id ?? ""
        let (kind, id) = request.engineKind
        let start: ComposeStart
        do throws(ClientError) {
            start = try await client.compose(
                kind, id: id, account: kind == .new && !fallback.isEmpty ? fallback : nil, mailto: request.mailtoLink)
        } catch {
            return nil
        }
        var files: [MailAttachmentData] = []
        if let id {
            for file in start.files {
                guard var data = try? await client.attachment(id, index: file.index) else { return nil }
                data.contentID = file.contentID
                files.append(data)
            }
        }
        let from = accounts.contains { $0.id == start.account } ? start.account : fallback
        let model = ComposeModel(
            start: start, kind: kind, startID: id, from: from, client: client, accounts: accounts, locale: locale,
            protectionUI: protectionUI, protectionScreens: protectionScreens, protectionAccount: protectionAccount,
            files: files, attachmentLimit: attachmentLimit)
        switch request.kind {
        case .to(let address):
            model.to = [address]
        case let .people(addresses, title):
            (model.to, model.subject) = (addresses, title)
        case .new, .reply, .replyAll, .forward, .draft, .mailto:
            break
        }
        model.snapshot = model.current
        model.readPeople()
        return model
    }
}

extension ComposeModel {
    /// Reads the people the owner knows writing from the account it goes out from, for the
    /// suggestions, while the sheet already shows; another account chosen reads its own.
    func readPeople() {
        let client = client
        let account = from
        peopleRead?.cancel()
        peopleRead = Task { [weak self] in
            let people = (try? await client.people(account: account)) ?? []
            guard !Task.isCancelled else { return }
            self?.people = people
        }
    }
}

extension ComposeRequest {
    /// The mailto link the message starts from; nil for any other request.
    var mailtoLink: String? {
        if case .mailto(let link) = kind { return link }
        return nil
    }

    /// What the engine writes for the request, and the message it starts from.
    var engineKind: (ComposeKind, String?) {
        switch kind {
        case .new, .to, .people, .mailto: (.new, nil)
        case .reply(let id): (.reply, id)
        case .replyAll(let id): (.replyAll, id)
        case .forward(let id): (.forward, id)
        case .draft(let id): (.draft, id)
        }
    }
}
