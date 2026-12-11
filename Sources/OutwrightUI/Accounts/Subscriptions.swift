// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import OutwrightClient

/// Why a subscribed calendar could not be checked, added or changed.
public enum SubscriptionAddError: Error, Sendable, Equatable {
    /// Not an HTTPS (or `webcal`) address with a host.
    case badAddress
    case failed(FeedFailure)
    /// The engine could not keep it.
    case store

    init(_ error: ClientError) {
        switch error {
        case .engine(code: "resolve_failed", _, _): self = .badAddress
        case let .engine(code: "subscription_failed", _, payload):
            self = .failed(payload?["failure"]?.string.flatMap(FeedFailure.init(rawValue:)) ?? .server)
        default: self = .store
        }
    }
}

/// The subscribed calendars on the engine: published calendars read from an address it keeps as a
/// secret, belonging to no account.
extension SettingsModel {
    /// The subscribed calendars; nil when the engine can't be read.
    public func readSubscriptions() async -> [CalendarRow]? {
        await onEngine { client throws(ClientError) in try await client.calendars() }?.filter(\.subscribed)
    }

    /// The calendars new events can go to; nil when the engine can't be read.
    public func writableCalendars() async -> [CalendarRow]? {
        await onEngine { client throws(ClientError) in try await client.calendars() }?
            .filter { !$0.readOnly && !$0.subscribed }
    }

    /// The subscribed calendars; none when the engine can't be read.
    public func subscriptions() async -> [CalendarRow] {
        await readSubscriptions() ?? []
    }

    /// Fetches and reads the address once: its name and how many events it holds.
    public func checkSubscription(_ text: String) async throws(SubscriptionAddError) -> SubscriptionPreview {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch await onEngineResult({ client throws(ClientError) in try await client.previewSubscription(address) }) {
        case let .success(preview): return preview
        case let .failure(error): throw SubscriptionAddError(error)
        }
    }

    /// Subscribes: the engine keeps the address in the system's secret store and fetches it once.
    /// The new calendar's id.
    public func addSubscription(
        _ text: String, name: String, color: Int?
    ) async throws(SubscriptionAddError) -> String {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let shade = color.map(CalendarColors.text)
        switch await onEngineResult({ client throws(ClientError) in
            try await client.subscribe(address, name: name, color: shade)
        }) {
        case let .success(calendar): return calendar.id
        case let .failure(error): throw SubscriptionAddError(error)
        }
    }

    /// Renames and recolours a subscribed calendar; the calendar as it is now.
    public func updateSubscription(
        _ cal: String, name: String, color: Int
    ) async throws(SubscriptionAddError) -> CalendarRow {
        let shade = CalendarColors.text(color)
        switch await onEngineResult({ client throws(ClientError) in
            try await client.updateSubscription(cal, name: name, color: shade)
        }) {
        case let .success(calendar): return calendar
        case let .failure(error): throw SubscriptionAddError(error)
        }
    }

    /// Fetches the subscribed calendars now.
    public func refreshSubscriptions() async {
        await app?.refreshOnEngine(.subscriptions)
    }

    /// Forgets the address, then the subscription and its events.
    public func removeSubscription(_ cal: String) async throws(SubscriptionAddError) {
        if case let .failure(error) = await onEngineResult({ client throws(ClientError) in
            try await client.unsubscribe(cal)
        }) {
            throw SubscriptionAddError(error)
        }
    }
}
