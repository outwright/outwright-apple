// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import SwiftUI

/// The account's calendar: on or off, and an address found outside the domain to say yes or no to. The
/// CalDAV address itself is under Server settings.
extension AccountSettingsView {
    @ViewBuilder var calendarSection: some View {
        Section {
            Toggle(isOn: calendarOn) { Text(ui: "Sync calendar") }
                .accessibilityIdentifier("account.calendarOn")
            if stored?.calendars.isOff == false {
                foundAddress
            }
        } header: {
            Text(ui: "Calendar")
        } footer: {
            if calendarsNotSaved {
                Text(uiNamingDevice: "The change couldn't be saved on this phone.").foregroundStyle(Theme.delete)
            } else {
                Text(uiNamingDevice: "Off, this account's calendar stays on the server but not on this phone.")
            }
        }
        .closesForQuit($isConfirmingCalDAVOff)
        .confirmationDialog(
            Text(ui: "\(unsentEvents) event changes that haven't reached the server will be lost."),
            isPresented: $isConfirmingCalDAVOff, titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                switchCalendar(on: false, confirmed: true)
            } label: {
                Text(ui: "Turn off the calendar")
            }
            Button(role: .cancel) {} label: {
                Text(ui: "Cancel")
            }
        }
    }

    /// An address found outside the domain, to say yes or no to.
    @ViewBuilder private var foundAddress: some View {
        if let parked = stored?.calendars.waiting {
            Text(ui: "The calendar is at \(Self.host(of: parked)), not at \(ownDomain).")
            Button {
                answerCalendarAddress(yes: true)
            } label: {
                Text(ui: "Allow")
            }
            .accessibilityIdentifier("account.confirmCalDAV")
            Button(role: .destructive) {
                answerCalendarAddress(yes: false)
            } label: {
                Text(ui: "Don't use")
            }
            .accessibilityIdentifier("account.declineCalDAV")
        }
    }

    /// The host a found address names, to say where it is.
    static func host(of url: String) -> String {
        URL(string: url)?.host() ?? url
    }

    /// The domain of the account's address.
    var ownDomain: String {
        AddAccountModel.domain(of: account.address) ?? account.address
    }

    /// The owner's yes (used from the next sync, which follows at once) or no to the address found
    /// outside the domain.
    private func answerCalendarAddress(yes: Bool) {
        Task {
            let kept = await app.settings.answerFoundDAVAddress(.calendars, yes: yes, for: account.id)
            if !kept { calendarsNotSaved = true }
        }
    }

    /// The switch: off with unsent event changes asks first.
    private var calendarOn: Binding<Bool> {
        Binding { stored?.calendars.isOff == false } set: { isOn in switchCalendar(on: isOn) }
    }

    /// Turns the calendar on (synced at once, its address looked for when it has none) or off;
    /// `confirmed` is the owner's yes to losing unsent changes.
    func switchCalendar(on isOn: Bool, confirmed: Bool = false) {
        Task {
            switch await app.settings.switchDAV(.calendars, on: isOn, for: account.id, confirmed: confirmed) {
            case .done: calendarsNotSaved = false
            case .asks(let unsent):
                unsentEvents = unsent
                isConfirmingCalDAVOff = true
            case .notSaved: calendarsNotSaved = true
            }
        }
    }
}
