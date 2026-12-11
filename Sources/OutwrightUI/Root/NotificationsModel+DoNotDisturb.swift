// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient

extension NotificationsModel {
    /// What is stored; one that has ended reads as off.
    public func doNotDisturb(defaults: UserDefaults = DoNotDisturbDefaults.shared) -> DoNotDisturb {
        let stored = DoNotDisturbDefaults.load(from: defaults)
        return stored.isActive(at: app?.now() ?? Date()) ? stored : DoNotDisturb()
    }

    /// The bell's choice: stored for the reminders and the notification extension, told to the engine
    /// (`do_not_disturb`, which a daemon announcing new mail itself keeps quiet with), shown, and
    /// ended by itself when its time comes. The reminders already handed over follow it: the engine
    /// hands them over again (`sync.reminders_again`).
    public func setDoNotDisturb(_ value: DoNotDisturb, defaults: UserDefaults = DoNotDisturbDefaults.shared) {
        DoNotDisturbDefaults.save(value, to: defaults)
        reloadDoNotDisturb(defaults: defaults)
        replanReminders(telling: value)
    }

    /// Tells the engine the bell as the engine answers (at the app's start, and each time it is
    /// reached again), when what it keeps differs: a value set before it kept one, or set while it
    /// was away, reaches it.
    func tellEngineTheBell() async {
        let until = Self.engineValue(doNotDisturbValue)
        await onEngine { client throws(ClientError) in
            let fields = try await client.settingsSnapshot().fields
            let kept = fields.first { $0.key == "do_not_disturb" }?.value.string ?? ""
            if kept != until { try await client.setSetting("do_not_disturb", to: until) }
        }
    }

    /// The bell as the engine keeps it: its end (ISO 8601), or "" for off.
    nonisolated static func engineValue(_ value: DoNotDisturb) -> String {
        value.until.map { ISO8601DateFormatter().string(from: $0) } ?? ""
    }

    /// Has the engine hand over the reminders again, quiet or loud as the bell now says; first tells
    /// it the bell's end, when given.
    private func replanReminders(telling value: DoNotDisturb? = nil) {
        let previous = doNotDisturbReplan
        let until = value.map(Self.engineValue)
        doNotDisturbReplan = Task {
            await previous?.value
            if let until {
                let told = await onEngineResult { client throws(ClientError) in
                    try await client.setSetting("do_not_disturb", to: until)
                }
                // Not answering yet is no failure: the engine hears the bell as it answers again.
                switch told {
                case .success: doNotDisturbNotTold = false
                case .failure(let error): doNotDisturbNotTold = !(app?.engineAnswersLater(error) ?? true)
                }
            }
            await onEngine { client throws(ClientError) in try await client.remindersAgain() }
        }
    }

    func reloadDoNotDisturb(defaults: UserDefaults = DoNotDisturbDefaults.shared) {
        doNotDisturbValue = doNotDisturb(defaults: defaults)
        doNotDisturbEnd?.cancel()
        guard let until = doNotDisturbValue.until else { return }
        let wait = doNotDisturbWait
        doNotDisturbEnd = Task { [weak self] in
            await wait(until)
            guard !Task.isCancelled else { return }
            self?.reloadDoNotDisturb(defaults: defaults)
            self?.replanReminders()
        }
    }
}
