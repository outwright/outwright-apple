// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import SwiftUI

/// The account's row that opens its automatic replies, with On or Off; shown only where the
/// account's server keeps them.
struct AutoRepliesSection: View {
    let app: AppModel
    let account: EngineAccount
    @State private var state: AutoReplies?

    var body: some View {
        Group {
            if AutoRepliesModel.showsRow(state), let state {
                Section {
                    PageLink {
                        AutoRepliesView(app: app, account: account, state: state)
                    } label: {
                        LabeledContent {
                            Text(ui: state.enabled || state.setElsewhere ? "On" : "Off")
                        } label: {
                            Text(ui: "Automatic replies")
                        }
                    }
                    .accessibilityIdentifier("account.autoReplies")
                }
            }
        }
        .task(id: app.attention(for: account.id)) {
            // The first visit starts the engine's look at the server: read again until it has one.
            let pauses: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)]
            if let read = await AutoRepliesModel.readDecided(app: app, account: account.id, pauses: pauses) {
                state = read
            }
        }
    }
}

/// Automatic replies: the switch, the message, a time period where the server takes one, and for a
/// Microsoft work account who outside the organization gets which reply.
struct AutoRepliesView: View {
    let app: AppModel
    let account: EngineAccount
    @State private var model: AutoRepliesModel
    @State private var message = ""
    @State private var outside = ""
    @FocusState private var editing: Field?

    private enum Field { case message, outside }

    init(app: AppModel, account: EngineAccount, state: AutoReplies?) {
        self.app = app
        self.account = account
        _model = State(initialValue: AutoRepliesModel(app: app, account: account.id, state: state))
        _message = State(initialValue: state?.message ?? "")
        _outside = State(initialValue: state?.externalMessage ?? "")
    }

    var body: some View {
        Form {
            if let state = model.state {
                notes(state)
                if model.isEditable { editor(state) }
            }
        }
        .navigationTitle(Text(ui: "Automatic replies"))
        .inlineNavigationTitle()
        .task {
            await model.load()
            message = model.state?.message ?? message
            outside = model.state?.externalMessage ?? outside
        }
        .onChange(of: editing) { left, _ in
            Task {
                if left == .message { await model.setMessage(message) }
                if left == .outside { await model.setOutsideText(outside) }
            }
        }
        .onChange(of: model.state?.message) { _, kept in
            // What the engine kept (a message cut at its length) shows, unless the owner is typing.
            if editing != .message, let kept { message = kept }
        }
        .onDisappear {
            Task {
                await model.leave(message: message)
                if model.hasOutsideMessage { await model.setOutsideText(outside) }
            }
        }
    }

    @ViewBuilder private func notes(_ state: AutoReplies) -> some View {
        if state.needsSignIn {
            Section {
                Text(
                    ui: app.setup.signsInFirst(account.id)
                        ? "Sign in to set automatic replies." : "Sign in again to set automatic replies.")
                SignInAgainButton(app: app, account: account)
            }
        }
        if state.setElsewhere {
            Section {
                Text(ui: "Automatic replies are set up on your server by another app. Change them there.")
                if state.replacedByOther {
                    Text(ui: "Another app set up automatic replies on your server, so Outwright's were turned off.")
                        .foregroundStyle(Theme.secondaryText)
                }
            }
        }
        if model.failed || !state.refused.isEmpty {
            Section {
                Group {
                    if state.refused.isEmpty || state.refused == "refused" {
                        Text(ui: "The server refused the automatic replies.")
                    } else {
                        Text(String(format: L10n.string("The server refused the automatic replies: %@"), state.refused))
                    }
                }
                .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder private func editor(_ state: AutoReplies) -> some View {
        Section {
            Toggle(isOn: Binding(get: { state.enabled }, set: { isOn in Task { await model.setEnabled(isOn) } })) {
                Text(ui: "Automatic replies")
            }
            .accessibilityIdentifier("autoReplies.enabled")
            if state.enabled {
                TextField(text: $message, axis: .vertical) { Text(ui: "Message") }
                    .lineLimit(4...12)
                    .focused($editing, equals: .message)
                    .accessibilityIdentifier("autoReplies.message")
            }
        }
        periodSection(state)
        audienceSection
    }

    @ViewBuilder private func periodSection(_ state: AutoReplies) -> some View {
        if model.showsPeriod {
            Section {
                Toggle(isOn: Binding(get: { model.hasPeriod }, set: { isOn in Task { await model.setPeriod(isOn) } })) {
                    Text(ui: "Reply during a time period")
                }
                .accessibilityIdentifier("autoReplies.period")
                if let start = state.start, let end = state.end {
                    let starts = Binding(get: { start }, set: { moment in Task { await model.setStart(moment) } })
                    DatePicker(selection: starts) {
                        Text(ui: "Starts")
                    }
                    DatePicker(
                        selection: Binding(get: { end }, set: { moment in Task { await model.setEnd(moment) } }),
                        in: start.addingTimeInterval(60)...
                    ) {
                        Text(ui: "Ends")
                    }
                }
            }
        }
    }

    @ViewBuilder private var audienceSection: some View {
        if model.showsAudience {
            Section {
                let inside = Binding(
                    get: { model.repliesOnlyInside }, set: { isOn in Task { await model.setOnlyInside(isOn) } })
                Toggle(isOn: inside) {
                    Text(ui: "Reply only to my organization")
                }
                if model.showsOutsideMessage {
                    Toggle(
                        isOn: Binding(
                            get: { model.hasOutsideMessage },
                            set: { isOn in
                                if isOn { outside = message }
                                Task { await model.setOutsideMessage(isOn) }
                            })
                    ) {
                        Text(ui: "Different reply for people outside my organization")
                    }
                    if model.hasOutsideMessage {
                        TextField(text: $outside, axis: .vertical) { Text(ui: "Message to people outside") }
                            .lineLimit(4...12)
                            .focused($editing, equals: .outside)
                    }
                }
            }
        }
    }
}
