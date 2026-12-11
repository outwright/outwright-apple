// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// One subscribed calendar: rename, colour, fetch now, remove.
struct SubscriptionView: View {
    let app: AppModel
    @State var subscription: CalendarRow
    let changed: () -> Void
    @State private var name: String
    @State private var color: Int?
    @State private var isRefreshing = false
    @State private var isConfirmingRemoval = false
    @State private var failure: SubscriptionAddError?
    @Environment(\.dismiss) private var dismiss

    init(app: AppModel, subscription: CalendarRow, changed: @escaping () -> Void) {
        self.app = app
        _subscription = State(initialValue: subscription)
        self.changed = changed
        _name = State(initialValue: subscription.name)
        _color = State(initialValue: subscription.colorValue)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    TextField(text: $name) { Text(ui: "Name") }
                        .multilineTextAlignment(.trailing)
                        .onSubmit { save() }
                        .accessibilityIdentifier("subscription.name")
                } label: {
                    Text(ui: "Name")
                }
                CalendarColorPicker(color: $color)
                    .onChange(of: color) { save() }
            }
            Section {
                LabeledContent {
                    Text(verbatim: subscription.host ?? "")
                } label: {
                    Text(ui: "Server")
                }
                SubscriptionRow(subscription: subscription)
                Button {
                    isRefreshing = true
                    Task {
                        await app.settings.refreshSubscriptions()
                        await reload()
                        isRefreshing = false
                    }
                } label: {
                    Text(ui: "Refresh now")
                }
                .disabled(isRefreshing)
                .accessibilityIdentifier("subscription.refresh")
            }
            Section {
                Button(role: .destructive) {
                    isConfirmingRemoval = true
                } label: {
                    Text(ui: "Remove subscribed calendar")
                }
                .accessibilityIdentifier("subscription.remove")
            } footer: {
                if let failure { failure.text.foregroundStyle(Theme.delete) }
            }
        }
        .navigationTitle(Text(verbatim: subscription.name))
        .inlineNavigationTitle()
        .onDisappear { keepOnLeaving() }
        .closesForQuit($isConfirmingRemoval)
        .confirmationDialog(
            Text(ui: "Remove this calendar from Outwright? The published calendar stays as it is."),
            isPresented: $isConfirmingRemoval, titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                remove()
            } label: {
                Text(ui: "Remove subscribed calendar")
            }
        }
    }

    private func remove() {
        Task {
            do throws(SubscriptionAddError) {
                try await app.settings.removeSubscription(subscription.id)
                changed()
                dismiss()
            } catch {
                failure = error
            }
        }
    }

    private func save() {
        let title = name.trimmingCharacters(in: .whitespaces)
        let shade = color ?? subscription.colorValue
        let calendar = subscription
        guard !title.isEmpty, title != calendar.name || shade != calendar.colorValue else { return }
        // Waited for at Quit, which closes the screen and so saves it.
        app.keepUntilQuit(Task {
            do throws(SubscriptionAddError) {
                subscription = try await app.settings.updateSubscription(calendar.id, name: title, color: shade)
                changed()
            } catch {
                failure = error
            }
        })
    }

    /// The page closes: a change not saved yet is kept, and a failure told where the owner now is.
    private func keepOnLeaving() {
        let title = name.trimmingCharacters(in: .whitespaces)
        let shade = color ?? subscription.colorValue
        guard !title.isEmpty, title != subscription.name || shade != subscription.colorValue else { return }
        let changed = changed
        app.settings.keepSubscription(subscription, name: title, color: shade) { changed() }
    }

    private func reload() async {
        if let fresh = await app.settings.subscriptions().first(where: { $0.id == subscription.id }) {
            subscription = fresh
        }
    }
}
