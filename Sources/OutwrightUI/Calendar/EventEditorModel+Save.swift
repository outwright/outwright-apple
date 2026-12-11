// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

extension EventEditorModel {
    // MARK: Saving

    /// Saves the event (new, the series, or one occurrence of it) on the engine, which queues it for
    /// the server; the event's id. The series' times move by as much as the occurrence's did, and its
    /// guests are told, by the engine. The same Save while one runs waits for it and saves nothing
    /// more; another (another scope, a changed form) is saved after it, a new event then as a change
    /// of the one the first made.
    func save(scope: EventScope) async throws(EventEditError) -> String {
        while let saving {
            if let calendar, savingWhat == saved(scope: scope, calendar: calendar) {
                return try await saving.value.get()
            }
            _ = await saving.value
        }
        guard let calendar else { throw .noCalendar }
        guard !endsBeforeStart else { throw .endBeforeStart }
        // #240 text: not confirmed
        guard eventID != nil || !madeUnconfirmed else { throw .store }
        let save = saved(scope: scope, calendar: calendar)
        let form = details
        let listed = people
        let running = Task { [app] () -> Result<String, EventEditError> in
            let (outcome, unconfirmed) = await EngineClient.writing { () throws(ClientError) in
                try await app.onEngineResult { client throws(ClientError) in try await client.save(save) }.get()
            }
            return self.saveEnded(outcome, unconfirmed: unconfirmed, of: save, form: form, people: listed)
        }
        saving = running
        savingWhat = save
        isSaving = true
        return try await running.value.get()
    }

    /// A save has ended: the event as saved is what a later Save changes (a new one made is the one
    /// edited from now on); a new event's save left unconfirmed (not answered, or cut off after it
    /// went) may have made it, so it is not saved as new again.
    private func saveEnded(
        _ outcome: Result<String, ClientError>, unconfirmed: Bool, of save: EventSave, form: EventForm,
        people: [Address]
    ) -> Result<String, EventEditError> {
        saving = nil
        savingWhat = nil
        isSaving = false
        switch outcome {
        case .success(let id):
            if save.id == nil {
                app.usage.signal(.eventCreated)
                eventID = id
            }
            opened = form
            openedPeople = people.map { $0.email.lowercased() }
            openedGuests = people.map { OutwrightClient.MailAddress(name: nil, email: $0.email) }
            return .success(id)
        case .failure:
            if unconfirmed, save.id == nil { madeUnconfirmed = true }
            return .failure(.store)
        }
    }

    /// What is saved: what is typed, trimmed, with the people as the guests.
    private func saved(scope: EventScope, calendar: String) -> EventSave {
        let trim = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var seen = Set<String>()
        let guests = people.compactMap { person -> OutwrightClient.MailAddress? in
            guard seen.insert(person.email.lowercased()).inserted else { return nil }
            let name = trim(person.name ?? "")
            return OutwrightClient.MailAddress(name: name.isEmpty ? nil : name, email: person.email)
        }
        let whole = scope == .event
        var save = EventSave(
            id: eventID, occurrence: editing?.occurrence, wholeSeries: whole, calendar: eventID == nil ? calendar : nil,
            title: trim(details.title), place: trim(details.place), notes: trim(details.notes),
            start: Self.editTime(details.start), end: Self.editTime(details.end, allDayEnd: isAllDay),
            reminder: details.reminder, showAs: details.showAs.rawValue, isPrivate: details.isPrivate,
            guests: guests, ruleParts: whole && !keepsUnreadRule ? savedRule : nil,
            rule: whole && keepsUnreadRule ? openedRuleText : nil)
        save.from = chosenOrganizer
        // An event's guests go only as what changed: the engine keeps the rest, those the editor
        // did not list among them. Every one taken off goes as no guests.
        if eventID != nil {
            let before = Set(openedPeople)
            let now = Set(guests.map { $0.email.lowercased() })
            if now.isEmpty, !before.isEmpty, morePeople == 0 {
                save.guests = []
            } else {
                save.guests = nil
                save.invite = guests.filter { !before.contains($0.email.lowercased()) }
                save.uninvite = openedGuests.filter { !now.contains($0.email.lowercased()) }
            }
        }
        return save
    }
}

extension EventEditorModel: UnsavedWork {
    /// Saved through `save` in the scope it opened in, as the editor's Save is; one that cannot be
    /// saved as it stands (no calendar, ending before it starts) or that would drop the series'
    /// changed occurrences, which the editor asks about first, is not, and the app stays on it.
    func saveForQuit() async -> Bool {
        guard canSave, !dropsOverrides else { return false }
        do throws(EventEditError) {
            _ = try await save(scope: scope)
            return true
        } catch {
            return false
        }
    }
}
