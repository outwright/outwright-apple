// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import OutwrightClient

/// Where leaving a message's list stands while it is not done.
public enum UnsubscribeState: Sendable, Equatable {
    case working
    /// It failed: the engine's words, or nil when it gave none.
    case failed(String?)
}

extension ThreadModel {
    /// Unsubscribe on a message (asked first by the banner): a link kind's page is given back for
    /// the link confirmation to open, and the engine is asked nothing; the engine leaves the other
    /// kinds, the banner working meanwhile, and on success every message of the same list in view
    /// shows it left.
    public func unsubscribe(_ id: String) -> URL? {
        guard let item = items.first(where: { $0.id == id }), let offer = item.content?.unsubscribe, !offer.done,
            unsubscribing[id] != .working
        else { return nil }
        if offer.kind == .link { return offer.link }
        unsubscribing[id] = .working
        let previous = leaving
        leaving = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let result = await app.onEngineResult { client throws(ClientError) in
                try await client.unsubscribe(message: id)
            }
            switch result {
            case .success:
                unsubscribing[id] = nil
                left(offer, account: item.row.account)
            case .failure(let error):
                if case .engine(_, let message, _) = error, !message.isEmpty {
                    unsubscribing[id] = .failed(message)
                } else {
                    unsubscribing[id] = .failed(nil)
                }
            }
        }
        return nil
    }

    /// Every message of the list in view, of the account, shows it left: the same list by its key,
    /// whatever name each shows.
    private func left(_ offer: MailUnsubscribe, account: String) {
        for index in items.indices
        where items[index].row.account == account && items[index].content?.unsubscribe?.key == offer.key {
            items[index].content?.unsubscribe?.done = true
        }
    }
}
