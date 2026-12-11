// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Observation
import OutwrightClient

/// What the server settings screen decides: the CardDAV and CalDAV addresses as typed, saved together
/// in one change; when the engine asks first (a blanked address loses unsent changes); and what Back,
/// Return and a yes or no to the question do.
@MainActor @Observable final class ServerSettingsModel {
    var cardDAV: String
    var calDAV: String
    /// The unsent changes the engine's question names, for each side it asks about.
    private(set) var unsentContacts = 0
    private(set) var unsentEvents = 0
    var isConfirmingCardDAVOff = false
    var isConfirmingCalDAVOff = false
    /// The owner pressed Back with an address blanked: a yes leaves the screen too.
    private(set) var isLeavingAfterAnswer = false
    var notSaved = false

    @ObservationIgnored private let app: AppModel
    let account: EngineAccount

    init(app: AppModel, account: EngineAccount) {
        self.app = app
        self.account = account
        let stored = app.accountDetails[account.id]
        cardDAV = stored?.contacts.address ?? ""
        calDAV = stored?.calendars.address ?? ""
    }

    /// The account's settings as the engine last gave them: a lookup or a switch changes the
    /// addresses behind this screen.
    var stored: EngineAccountDetails? { app.accountDetails[account.id] }

    /// "Use JMAP" is shown only while the account's server offers JMAP.
    var showsUseJMAP: Bool { stored?.jmapOffered == true }

    /// The owner's Use JMAP: the choice just made while the engine takes it, else as the engine
    /// keeps it, on until turned off.
    var useJMAP: Bool { chosenUseJMAP ?? stored?.useJMAP ?? true }
    /// The owner's last choice, until the engine has answered it.
    private var chosenUseJMAP: Bool?
    /// Counts the owner's choices, so an answer to an earlier one leaves a later one shown.
    @ObservationIgnored private var useJMAPChoices = 0

    /// The owner's switch, shown at once: the engine moves the account's mail to JMAP or back to
    /// IMAP by itself; a switch the engine could not keep goes back to what it keeps, and is said so.
    @discardableResult
    func chooseUseJMAP(_ isOn: Bool) -> Task<Void, Never> {
        chosenUseJMAP = isOn
        useJMAPChoices &+= 1
        let choice = useJMAPChoices
        return Task {
            do throws(AccountSettingsError) {
                try await app.settings.setUseJMAP(isOn, for: account.id)
            } catch {
                notSaved = true
            }
            if useJMAPChoices == choice { chosenUseJMAP = nil }
        }
    }

    /// The stored CardDAV and CalDAV addresses ("" for none).
    var storedCardDAV: String { stored?.contacts.address ?? "" }
    var storedCalDAV: String { stored?.calendars.address ?? "" }

    /// An address is blanked where one is stored: leaving asks first.
    var isBlanking: Bool { Self.isBlanking(cardDAV, storedCardDAV) || Self.isBlanking(calDAV, storedCalDAV) }

    /// The typed address is blank where a stored one is.
    static func isBlanking(_ typed: String, _ stored: String) -> Bool {
        typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !stored.isEmpty
    }

    /// The stored address changed (a lookup found one, the switch, a refresh): the field shows it,
    /// unless the owner has typed something else, so a field left behind is never saved over it.
    func storedChanged(_ kind: DAVKind, from old: String, to new: String) {
        switch kind {
        case .contacts: if cardDAV == old { cardDAV = new }
        case .calendars: if calDAV == old { calDAV = new }
        }
    }

    /// Back with an address blanked: saves, asking first when the engine does; true when the screen
    /// may go at once, false while a question is open (a yes leaves then).
    func leave() async -> Bool {
        if await save() {
            isLeavingAfterAnswer = true
            return false
        }
        return true
    }

    /// Yes to turning a side off: the contacts' yes asks the calendar's question when it has one (one
    /// question at a time); the last yes saves; true when the screen goes now (Back asked).
    func confirmOff(_ kind: DAVKind) async -> Bool {
        if kind == .contacts, unsentEvents > 0 {
            isConfirmingCalDAVOff = true
            return false
        }
        await save(confirmed: true)
        return isLeavingAfterAnswer
    }

    /// No: the field shows the stored address again, nothing is saved, and the screen stays.
    func cancelOff(_ kind: DAVKind) {
        switch kind {
        case .contacts: cardDAV = storedCardDAV
        case .calendars: calDAV = storedCalDAV
        }
        unsentContacts = 0
        unsentEvents = 0
        isLeavingAfterAnswer = false
    }

    /// The screen goes some other way (Quit, a swipe): what was typed is kept, nothing asked; a change
    /// the engine would ask about is not saved.
    func keepOnLeaving() async {
        await save(leaving: true)
    }

    /// Return in the CardDAV field: saves what was typed, as `save` does.
    @discardableResult
    func saveCardDAV() async -> Bool { await save() }

    /// Return in the CalDAV field: saves what was typed, as `save` does.
    @discardableResult
    func saveCalDAV() async -> Bool { await save() }

    /// The typed address of a side, trimmed, when it differs from the stored one; nil when it does not.
    private func changed(_ field: String, stored: String) -> String? {
        let typed = field.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed == stored ? nil : typed
    }

    /// Saves both typed addresses that differ from the stored ones, in one change; true when the
    /// engine asks first instead (a blank one loses unsent changes) and the question is open, unless
    /// the owner already said yes. Leaving any other way asks nothing and keeps nothing it would ask
    /// about.
    @discardableResult
    private func save(confirmed: Bool = false, leaving: Bool = false) async -> Bool {
        let calendars = changed(calDAV, stored: storedCalDAV)
        let contacts = changed(cardDAV, stored: storedCardDAV)
        guard calendars != nil || contacts != nil else { return false }
        do throws(AccountSettingsError) {
            try await app.settings.setDAVAddresses(
                calDAV: calendars, cardDAV: contacts, for: account.id, chosen: confirmed)
        } catch {
            if case .loses(let loss) = error, !leaving {
                unsentContacts = loss.contacts
                unsentEvents = loss.events
                if loss.contacts > 0 {
                    isConfirmingCardDAVOff = true
                } else {
                    isConfirmingCalDAVOff = true
                }
                return true
            }
            if case .loses = error { return false }
            // Leaving, the screen is gone: the failure is told where the owner now is.
            if leaving { app.settings.notSaved = true } else { notSaved = true }
            return false
        }
        unsentContacts = 0
        unsentEvents = 0
        let (app, id) = (app, account.id)
        Task {
            if calendars != nil { await app.settings.refreshDAV(.calendars, of: id) }
            if contacts != nil { await app.settings.refreshDAV(.contacts, of: id) }
        }
        return false
    }
}
