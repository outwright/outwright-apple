// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

extension SearchView {
    // MARK: - Results

    var results: some View {
        // A new chip is a new list, which starts at the top.
        resultList.id(model.chip)
    }

    private var resultList: some View {
        List {
            ForEach(model.sections) { section in
                Section {
                    ForEach(section.results) { result in
                        row(result)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
                    }
                } header: {
                    sectionHeader(section)
                }
            }
            if serverWait.isShown {
                VStack(spacing: 6) {
                    ProgressView()
                    if !model.stillSearching.isEmpty {
                        serverNote(Text(ui: "Still searching \(model.stillSearching.formatted(.list(type: .and)))…"))
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
            } else if model.emptyState == .hasResults, !serverNotes.isEmpty {
                VStack(spacing: 6) {
                    ForEach(serverNotes.indices, id: \.self) { serverNote(serverNotes[$0]) }
                }
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
            }
        }
        .onChange(of: model.isAskingServers, initial: true) { _, asking in serverWait.set(asking) }
        .onAppear { serverWait.set(model.isAskingServers) }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .opensAttachment($opening)
        .overlay {
            if model.emptyState == .failed {
                ContentUnavailableView {
                    Label { Text(ui: "The list couldn't be read. Try again.") } icon: {
                        Image(systemName: Icons.warningFilled)
                    }
                } description: {
                    ForEach(serverNotes.indices, id: \.self) { serverNotes[$0] }
                }
            } else if model.emptyState != .hasResults {
                ContentUnavailableView {
                    Label { Text(ui: "No results") } icon: { Image(systemName: Icons.search) }
                } description: {
                    switch (model.emptyState == .nothingAnywhere, inMacColumn) {
                    case (true, false): Text(uiNamingDevice: "No results on this phone or the server")
                    case (false, false): Text(ui: "Press Search to look on the server too.")
                    case (true, true): Text(ui: "No results here or on the server")
                    case (false, true): Text(ui: "Press Return to look on the server too.")
                    }
                    ForEach(serverNotes.indices, id: \.self) { serverNotes[$0] }
                }
            }
        }
    }

    /// The accounts that ran out of time in the search on the servers, and those that could not be
    /// searched, once it is done.
    private var serverNotes: [Text] {
        guard !model.isAskingServers else { return [] }
        var notes: [Text] = []
        // Part of what is shown could not be read: what is missing is not taken for nothing found.
        if model.readFailed, model.emptyState == .hasResults {
            notes.append(Text(ui: "The list couldn't be read. Try again."))
        }
        if !model.didNotFinish.isEmpty {
            notes.append(Text(ui: "Couldn't finish searching \(model.didNotFinish.formatted(.list(type: .and)))"))
        }
        if !model.couldNotSearch.isEmpty {
            notes.append(Text(ui: "Couldn't search \(model.couldNotSearch.formatted(.list(type: .and)))"))
        }
        return notes
    }

    /// A line under the results about the search on the servers.
    private func serverNote(_ text: Text) -> some View {
        text
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }

    /// The group's name, and under All a See all that picks that kind's chip.
    @ViewBuilder
    private func sectionHeader(_ section: SearchSection) -> some View {
        if let chip = Self.chip(section.kind), model.chip == .all, model.token == nil {
            HStack {
                SectionHeader(Self.title(chip))
                Spacer()
                if section.hasMore {
                    Button {
                        model.chip = chip
                    } label: {
                        Text(ui: "See all")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("search.seeAll")
                }
            }
        }
    }

    private static func chip(_ kind: SearchSection.Kind) -> SearchChip? {
        switch kind {
        case .suggestions: nil
        case .people: .people
        case .messages: .mail
        case .events: .events
        case .files: .files
        }
    }

    // Each row sets its own identifiers: one set around a row would win over those of the buttons
    // inside it (the person row's card button).
    @ViewBuilder
    private func row(_ result: SearchResult) -> some View {
        switch result {
        case .person(let person):
            SearchPersonRow(
                person: person, query: model.query,
                choose: {
                    if model.choose(person) {
                        model.query = ""
                    } else {
                        openCard(person)
                    }
                },
                openCard: { openCard(person) })
        case .event(let event):
            Button {
                app.pendingEvent = event.request
                app.searchHandedOver()
            } label: {
                SearchEventRow(event: event, query: model.query)
            }
            .accessibilityIdentifier("search.event")
        case .file(let file):
            Button {
                openFile(file)
            } label: {
                HStack(spacing: 16) {
                    FileIcon(name: file.name)
                    twoLines(SearchModel.highlighted(file.name, query: model.query), byline(file.message))
                }
            }
            .accessibilityIdentifier("search.result")
        case .message(let message):
            messageRow(message)
                .accessibilityIdentifier("search.result")
        case .suggestion(let text):
            Button {
                model.query = text
                Task { await model.submit() }
            } label: {
                SearchSuggestionRow(text: text, query: model.query)
            }
            .accessibilityIdentifier("search.suggestion")
        }
    }

    /// A message hit as the inbox shows it, with its folder.
    private func messageRow(_ message: MailRow) -> some View {
        Button {
            open(message)
        } label: {
            MessageRowView(
                row: message,
                label: DaySections.rowLabel(message.date, now: Date(), calendar: .autoupdatingCurrent),
                folderName: model.folderName(message.folder))
        }
    }

    private func openCard(_ person: SearchPerson) {
        let address = person.address.map { MailAddress(name: $0.name, email: $0.email) }
        app.pendingPerson = PersonRequest(address: address, contact: person.contact)
        app.searchHandedOver()
    }

    /// Opens the file the engine holds; when it is gone (or another is there now), its message.
    private func openFile(_ file: FileHit) {
        Task {
            guard let data = await app.attachment(file.message.id, index: file.index), data.name == file.name else {
                open(file.message)
                return
            }
            opening = ShownAttachment(file: data, from: AttachmentSource(message: file.message.id, index: file.index))
        }
    }

    func twoLines(_ first: AttributedString, _ second: Text) -> some View {
        SearchTwoLines(first: first, second: second)
    }
}
