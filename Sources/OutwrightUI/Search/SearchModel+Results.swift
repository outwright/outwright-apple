// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// What one query found, before the chip picks from it.
struct SearchFound {
    var people: [SearchPerson] = []
    var events: [CalendarEventRow] = []
    var messages: [MailRow] = []
    var files: [FileHit] = []
    var suggestions: [String] = []
}

extension SearchModel {
    /// The accounts still being asked in the search on the servers under way, by name.
    public var stillSearching: [String] { accountNames(searchingAccounts.filter { !doneAccounts.contains($0) }) }
    /// The accounts that ran out of time in the last search on the servers, by name: what they
    /// found by then is shown.
    public var didNotFinish: [String] { accountNames(timedOutAccounts) }
    /// The accounts whose servers could not be searched in the last search on the servers, by name.
    public var couldNotSearch: [String] { accountNames(failedAccounts) }

    /// The names of the accounts `ids` name, in that order: an account's own name, else its address.
    private func accountNames(_ ids: [String]) -> [String] {
        ids.compactMap { id in
            app.engineAccounts.first { $0.id == id }.map { $0.name.isEmpty ? $0.address : $0.name }
        }
    }

    /// Asks the servers once per search for mail not held that it finds, which the engine then
    /// holds until search closes; after search has closed nothing more is asked, and what an
    /// answer then brings in is let go at once.
    func ask(_ asks: [MailSearchAsk]) async {
        let fresh = asks.filter { !asked.contains($0) }
        guard !isClosed, !fresh.isEmpty else {
            schedule(after: .zero)
            await resultsSettled()
            return
        }
        isAskingServers = true
        timedOutAccounts = []
        failedAccounts = []
        for search in fresh {
            asked.insert(search)
            askRound &+= 1
            let round = askRound
            // Which accounts are asked is the engine's to say; each account's finds show as it
            // answers, the slower accounts still asked.
            let told: @Sendable (SearchServerProgress) -> Void = { [weak self] news in
                Task { @MainActor in self?.serversTold(news, round: round) }
            }
            let answer = await app.onEngineResult { client throws(ClientError) in
                try await client.search(search, limit: 1, server: true, progress: told)
            }
            let page = try? answer.get()
            // Failed on the engine: no account was searched, and each is named. A search cancelled
            // or an engine suspended searched nothing, and names none.
            if case .failure(let error) = answer, engineFailed(error) {
                for id in (searchingAccounts.isEmpty ? app.engineAccounts.map(\.id) : searchingAccounts)
                where !failedAccounts.contains(id) && !doneAccounts.contains(id) {
                    failedAccounts.append(id)
                }
            }
            searchingAccounts = []
            doneAccounts = []
            broughtIn.formUnion(page?.broughtIn ?? [])
            for id in page?.timedOut ?? [] where !timedOutAccounts.contains(id) {
                timedOutAccounts.append(id)
            }
            for id in page?.failed ?? [] where !failedAccounts.contains(id) {
                failedAccounts.append(id)
            }
            // Not answered, or not by every account: the next submit asks again.
            if page == nil || !(page?.failed ?? []).isEmpty || !(page?.timedOut ?? []).isEmpty {
                asked.remove(search)
            }
        }
        isAskingServers = false
        guard !isClosed else {
            forgetBroughtIn()
            return
        }
        schedule(after: .zero)
        await resultsSettled()
    }

    /// Whether a search on the servers ended by the engine failing it, not by being cancelled or by
    /// an engine that is only suspended or starting.
    private func engineFailed(_ error: ClientError) -> Bool {
        if Task.isCancelled || app.engineAnswersLater(error) { return false }
        if case .engine(code: "cancelled", _, _) = error { return false }
        return true
    }

    /// What the servers' search of `round` told: the accounts it asks, or one account done with
    /// it, no longer being asked, whose finds are held now, so the list is redone to show them;
    /// after search has closed they go at once.
    private func serversTold(_ news: SearchServerProgress, round: Int) {
        switch news {
        case let .asking(accounts):
            if round == askRound, isAskingServers { searchingAccounts = accounts }
        case let .done(done):
            if round == askRound, isAskingServers { doneAccounts.insert(done.account) }
            accountAnswered(done)
        }
    }

    /// What an account brought in is held now, so the list is redone to show it; after search
    /// has closed that goes at once.
    private func accountAnswered(_ done: SearchAccountDone) {
        let ids = done.broughtIn
        guard !ids.isEmpty else { return }
        broughtIn.formUnion(ids)
        guard !isClosed else {
            forgetBroughtIn()
            return
        }
        schedule(after: .zero)
    }

    /// The mail the servers brought in goes again, unless it was opened (the engine keeps one
    /// with a change waiting for the server), so it does not linger in folder lists.
    func forgetBroughtIn() {
        let ids = broughtIn.sorted()
        broughtIn = []
        guard !ids.isEmpty else { return }
        let previous = forgetting
        forgetting = Task { [app] in
            await previous?.value
            await app.onEngine { client throws(ClientError) in try await client.forgetFound(ids) }
        }
    }

    /// Queues `asks` behind any ask under way, so one search is asked once and one at a time.
    func enqueueAsk(_ asks: [MailSearchAsk]) {
        let previous = asking
        asking = Task { [weak self] in
            await previous?.value
            await self?.ask(asks)
        }
    }

    /// What the servers are asked for what is shown now: the words, or a person's mail by all of
    /// their addresses; nothing for neither.
    var serverAsks: [MailSearchAsk] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let age = SearchFilters(olderThan: filter.olderThan)
        guard let token else {
            return text.isEmpty && age.olderThan == nil ? [] : [Self.ask(text, filter: age)]
        }
        return [personAsk(token, text, filter: age)]
    }

    /// The person, their direction or the age changed: the list is redone and, for a person or
    /// older mail, the servers asked.
    func changedAsking() {
        schedule(after: .zero)
        guard token != nil || filter.olderThan != nil else { return }
        enqueueAsk(serverAsks)
    }

    func schedule(after delay: Duration) {
        pending?.cancel()
        generation &+= 1
        let wanted = generation
        pending = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            self?.rerunWaits = false
            await self?.update(wanted)
        }
    }

    private func update(_ wanted: Int) async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let token {
            await updatePerson(token, text, wanted)
            return
        }
        guard !text.isEmpty else {
            allResults = []
            readFailed = false
            return
        }
        let (chip, filter) = (chip, filter)
        guard let read = await found(text, chip: chip, filter: filter, wanted: wanted) else { return }
        var found = read.0
        let broke = read.1
        // Mail first, files as soon as they are read.
        allResults = compose(found)
        readFailed = broke
        guard chip == .all || chip == .files else { return }
        let files = await files(Self.ask(text, filter: SearchFilters(olderThan: filter.olderThan)))
        guard wanted == generation, !Task.isCancelled else { return }
        found.files = files ?? []
        allResults = compose(found)
        readFailed = broke || files == nil
    }

    /// What `text` finds under `chip` before files (mail, people, events, suggestions), and whether a
    /// read of it failed; nil when a newer search took over.
    private func found(
        _ text: String, chip: SearchChip, filter: SearchFilters, wanted: Int
    ) async -> (SearchFound, Bool)? {
        var found = SearchFound()
        let messages = await mail(Self.ask(text, filter: filter))
        var broke = messages == nil
        found.messages = messages ?? []
        guard wanted == generation, !Task.isCancelled else { return nil }
        if chip == .all || chip == .people {
            let (matched, contacts) = await peopleFound(text)
            if contacts == nil { broke = true }
            guard wanted == generation, !Task.isCancelled else { return nil }
            found.people = persons(matched, contacts: contacts ?? [], senders: chip == .people ? found.messages : [])
        }
        if chip == .all || chip == .events {
            // Under All one more than shown, to know whether there is more.
            let events = await events(text, limit: chip == .all ? Self.allLimit + 1 : Self.peopleLimit)
            if events == nil { broke = true }
            found.events = events ?? []
        }
        if chip == .all {
            found.suggestions = await suggestions(text, limit: Self.allLimit + 1)
        }
        guard wanted == generation, !Task.isCancelled else { return nil }
        return (found, broke)
    }

    /// The people known that `text` matches, and the contacts the engine finds for it (nil when its
    /// search failed).
    private func peopleFound(_ text: String) async -> (known: [Address], contacts: [SearchPerson]?) {
        let contacts = await searched { client throws(ClientError) in
            try await client.searchContacts(text, limit: Self.peopleLimit)
        }
        // The people known are looked through off the main actor: there may be many.
        let known = people
        let matched = await Task.detached {
            known.filter { PeopleIndex.matches(name: $0.name, email: $0.email, text) }
        }.value
        return (matched, contacts?.map(SearchPerson.init(contact:)))
    }

    /// The person's mail (From or To), narrowed by the words and the filter: all of it under All
    /// and Mail, the person under People, its files (whatever the filter) under Files.
    private func updatePerson(_ person: SearchPerson, _ text: String, _ wanted: Int) async {
        switch chip {
        case .all, .mail:
            let found = await mail(personAsk(person, text, filter: filter))
            guard wanted == generation, !Task.isCancelled else { return }
            allResults = (found ?? []).map(SearchResult.message)
            readFailed = found == nil
        case .people:
            allResults = [.person(person)]
            readFailed = false
        case .events:
            allResults = []
            readFailed = false
        case .files:
            allResults = []
            let files = await files(personAsk(person, text, filter: SearchFilters(olderThan: filter.olderThan)))
            guard wanted == generation, !Task.isCancelled else { return }
            allResults = (files ?? []).map(SearchResult.file)
            readFailed = files == nil
        }
    }

    /// The search of a person's mail by all of their addresses, in the direction chosen, with the
    /// words and the filter.
    func personAsk(_ person: SearchPerson, _ text: String, filter: SearchFilters) -> MailSearchAsk {
        var ask = Self.ask(text, filter: filter)
        ask.people = Array(person.emails.prefix(Self.personAddresses))
        ask.direction = direction == .from ? .from : .to
        return ask
    }

    /// The mail the search finds, newest first, up to `localLimit` and at most `maxPages` pages; nil
    /// when the engine could not be searched.
    private func mail(_ ask: MailSearchAsk) async -> [MailRow]? {
        let found = await searched { client throws(ClientError) -> [MailRow] in
            var page = try await client.search(ask, limit: 100)
            var all = page.rows
            var pages = 1
            while all.count < Self.localLimit, pages < Self.maxPages, let cursor = page.next {
                page = try await client.search(ask, cursor: cursor)
                all += page.rows
                pages += 1
            }
            return all
        }
        return found.map { Array($0.prefix(Self.localLimit)) }
    }

    /// The files of the mail the search finds whose bodies are held; nil when they could not be read.
    private func files(_ ask: MailSearchAsk) async -> [FileHit]? {
        let found = await searched { client throws(ClientError) in try await client.files(ask) }
        return found?.map(FileHit.init)
    }

    /// The search for typed words and a filter: the words go as they were typed, searched as words.
    nonisolated static func ask(_ text: String, filter: SearchFilters) -> MailSearchAsk {
        MailSearchAsk(
            text: text, unread: filter.unread ? true : nil, flagged: filter.flagged ? true : nil,
            attachment: filter.attachments ? true : nil, before: filter.olderThan)
    }

    private func compose(_ found: SearchFound) -> [SearchResult] {
        switch chip {
        case .all:
            var more = Set<SearchSection.Kind>()
            if found.people.count > Self.allLimit { more.insert(.people) }
            if found.events.count > Self.allLimit { more.insert(.events) }
            if found.suggestions.count > Self.allLimit { more.insert(.suggestions) }
            moreFound = more
            return Array(found.suggestions.prefix(Self.allLimit)).map(SearchResult.suggestion)
                + Array(found.people.prefix(Self.allLimit)).map(SearchResult.person)
                + found.messages.map(SearchResult.message)
                + Array(found.events.prefix(Self.allLimit)).map(SearchResult.event)
                + found.files.map(SearchResult.file)
        case .mail:
            return found.messages.map(SearchResult.message)
        case .people:
            return found.people.map(SearchResult.person)
        case .events:
            return found.events.map(SearchResult.event)
        case .files:
            return found.files.map(SearchResult.file)
        }
    }

    /// The events whose text holds the words, from the engine (`calendar.search`); nil when they
    /// could not be read.
    private func events(_ text: String, limit: Int) async -> [CalendarEventRow]? {
        await searched { client throws(ClientError) in try await client.searchEvents(text, limit: limit) }
    }

    /// The contacts that matched, then people mail was exchanged with whose name or address matches,
    /// then (under People) the senders of the mail found; one row per person, never the owner.
    private func persons(_ matched: [Address], contacts: [SearchPerson], senders: [MailRow]) -> [SearchPerson] {
        let ownAddresses = ownAddresses
        var seen = Set(contacts.flatMap(\.emails)).union(ownAddresses)
        // The owner's own card is no one to find; a person in two address books is one row.
        var known = Set<String>()
        var found: [SearchPerson] = []
        for person in contacts where person.emails.allSatisfy({ !ownAddresses.contains($0) }) {
            guard person.emails.isEmpty || known.isDisjoint(with: person.emails) else { continue }
            known.formUnion(person.emails)
            found.append(person)
        }
        let others = matched + senders.map { Address(name: $0.from.name, email: $0.from.email) }
        for address in others where found.count < Self.peopleLimit {
            let key = address.email.lowercased()
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            found.append(SearchPerson(address: address))
        }
        return Array(found.prefix(Self.peopleLimit))
    }

    /// Completions of the word being typed (the letters and digits at the end of `text`), with all
    /// that comes before it kept as typed. None once the text ends in anything else.
    func suggestions(_ text: String, limit: Int = allLimit) async -> [String] {
        var start = text.endIndex
        var count = 0
        while start > text.startIndex, count < 64 {
            let before = text.index(before: start)
            guard text[before].isLetter || text[before].isNumber else { break }
            start = before
            count += 1
        }
        guard start < text.endIndex else { return [] }
        let lead = String(text[..<start])
        let word = String(text[start...])
        let words = await app.onEngine { client throws(ClientError) in try await client.suggest(word, limit: limit) }
        return (words ?? []).map { lead + $0 }
    }
}

extension SearchModel: MailListener {
    /// Mail changed in an account the search covers (every account): it runs again, once the
    /// changes of a sync have settled (as typing does), not once per change while typing goes on.
    func mailChanged(_ change: MailBroadcast) {
        guard !isClosed, token != nil || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard !rerunWaits else { return }
        rerunWaits = true
        schedule(after: debounce)
    }

    func foldersChanged(account: String) {}
}
