// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Observation
import OutwrightClient

/// What Settings changes on the engine: each account's settings (`AccountSettings`), the subscribed
/// calendars (`Subscriptions`) and the phone's default signature (`DefaultSignature`).
/// `AppModel.settings`.
@Observable @MainActor
public final class SettingsModel: AppDomain {
    @ObservationIgnored weak var app: AppModel?
    /// The account being removed, while its mail is deleted (`removeAccount`).
    public internal(set) var removal: AccountRemoval?
    /// The account being reset, while its mail is deleted (`resetAccount`).
    public internal(set) var reset: AccountRemoval?
    /// A change kept as its page closed was not saved: Settings and the mail say so, where the owner
    /// now is, until the owner taps it away.
    public var notSaved = false

    init() {}

    /// Keeps a change as its page closes, waited for at Quit (which closes the page and so saves it):
    /// `save` says whether it was kept, and one that was not is told (`notSaved`).
    func keepOnLeaving(_ save: @escaping @MainActor () async -> Bool) {
        app?.keepUntilQuit(Task { [weak self] in
            if await !save() { self?.notSaved = true }
        })
    }

    /// What the owner changed of the account's names, kept as its page closes.
    func keepNames(_ id: String, _ names: AccountNames) {
        keepOnLeaving { [weak self] in
            do throws(AccountSettingsError) {
                try await self?.updateAccount(id, names)
                return true
            } catch {
                return false
            }
        }
    }

    /// A subscribed calendar's name and colour, kept as its page closes; `kept` is told once they are.
    func keepSubscription(
        _ calendar: CalendarRow, name: String, color: Int, kept: @escaping @MainActor () -> Void = {}
    ) {
        keepOnLeaving { [weak self] in
            do throws(SubscriptionAddError) {
                _ = try await self?.updateSubscription(calendar.id, name: name, color: color)
                kept()
                return true
            } catch {
                return false
            }
        }
    }
}
