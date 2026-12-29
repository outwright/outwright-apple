// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import Observation
public import OutwrightClient

/// The chips under the search field.
public enum SearchChip: CaseIterable, Sendable {
    case all, mail, people, events, files
}

/// One group of the results.
public struct SearchSection: Identifiable, Sendable {
    public enum Kind: Hashable, Sendable { case suggestions, people, messages, events, files }
    public let kind: Kind
    public let results: [SearchResult]
    public let hasMore: Bool
    public var id: Kind { kind }
}

/// What narrows a list of mail in search: unread, flagged, with files, older than an instant.
public struct SearchFilters: Hashable, Sendable {
    public var unread: Bool
    public var flagged: Bool
    public var attachments: Bool
    /// Only mail from before this instant.
    public var olderThan: Date?

    public init(unread: Bool = false, flagged: Bool = false, attachments: Bool = false, olderThan: Date? = nil) {
        self.unread = unread
        self.flagged = flagged
        self.attachments = attachments
        self.olderThan = olderThan
    }

    /// How many of unread, flagged and attachments are on.
    public var count: Int { [unread, flagged, attachments].filter { $0 }.count }
}

/// Mail a person sent (`from`), or mail to them or copied to them (`to`).
public enum SearchDirection: Hashable, Sendable {
    case from, to
}

/// The last searches the owner made and the messages opened from search, newest first, kept on
/// this phone (`UserDefaults`; no message text, only the engine's ids).
public struct RecentSearches: @unchecked Sendable {
    static let key = "recentSearches"
    static let itemsKey = "recentSearchMessages"
    static let limit = 10
    static let itemLimit = 5
    let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var all: [String] {
        Array((defaults.stringArray(forKey: Self.key) ?? []).prefix(Self.limit))
    }

    public func add(_ search: String) {
        let text = String(search.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !text.isEmpty else { return }
        let rest = all.filter { $0.caseInsensitiveCompare(text) != .orderedSame }
        defaults.set(Array(([text] + rest).prefix(Self.limit)), forKey: Self.key)
    }

    public var items: [String] {
        Array((defaults.stringArray(forKey: Self.itemsKey) ?? []).prefix(Self.itemLimit))
    }

    public func addItem(_ id: String) {
        let rest = items.filter { $0 != id }
        defaults.set(Array(([id] + rest).prefix(Self.itemLimit)), forKey: Self.itemsKey)
    }

    public func clear() {
        defaults.removeObject(forKey: Self.key)
        defaults.removeObject(forKey: Self.itemsKey)
    }
}

/// Search: before typing, frequent people, recent items and recent searches; while typing (after
/// a short pause), what the engine holds; on submit, also the servers for mail older than the sync
/// window. A `mail` broadcast runs the search again.
@Observable @MainActor
public final class SearchModel {
    nonisolated static let localLimit = 200
    /// Most people, events and suggestions under All.
    nonisolated static let allLimit = 3
    /// Most people under People.
    nonisolated static let peopleLimit = 50
    /// Most addresses one person's mail is looked up by.
    nonisolated static let personAddresses = 5
    /// The most pages one search of a person's mail is read for.
    nonisolated static let maxPages = 10

    public var query = "" {
        didSet {
            guard query != oldValue else { return }
            // Back to the start: the recent items as they now stand (one may have been opened or deleted).
            if query.isEmpty {
                reloadRecentItems()
                submitted = false
                timedOutAccounts = []
                failedAccounts = []
                // The filter row goes with nothing left to filter, and so do its filters.
                if token == nil { filter = SearchFilters() }
            }
            schedule(after: debounce)
        }
    }
    /// The person whose mail is shown (From / To), the typed words narrowing it.
    public private(set) var token: SearchPerson?
    public var direction: SearchDirection = .from {
        didSet { if direction != oldValue { changedAsking() } }
    }
    public var filter = SearchFilters() {
        didSet {
            guard filter != oldValue else { return }
            if filter.olderThan == oldValue.olderThan {
                schedule(after: .zero)
            } else {
                changedAsking()
            }
        }
    }
    /// Only mail older than six months: the servers are asked at once.
    public var olderThanSixMonths: Bool {
        get { filter.olderThan != nil }
        set { filter.olderThan = newValue ? Calendar.current.date(byAdding: .month, value: -6, to: now()) : nil }
    }
    /// A search was submitted (the Search key) since the field was last empty.
    public private(set) var submitted = false
    /// The filters are offered over a list of mail: a person's, or a submitted search's.
    public var showsFilterRow: Bool { (token != nil || submitted) && (chip == .all || chip == .mail) }
    public var chip: SearchChip = .all {
        didSet { if chip != oldValue { schedule(after: .zero) } }
    }
    public private(set) var recentSearches: [String]
    public private(set) var recentItems: [MailRow] = []
    public private(set) var frequentPeople: [Address]
    /// Everything found, staged messages too.
    var allResults: [SearchResult] = [] {
        didSet { PerfMarks.shown(.search, content: allResults.map(\.id)) }
    }
    /// What was found, without the messages (and their files) waiting out an undo.
    public var results: [SearchResult] {
        let hidden = staged?.hidden ?? []
        guard !hidden.isEmpty else { return allResults }
        return allResults.filter { result in
            guard let message = result.message?.id ?? result.file?.message.id else { return true }
            return !hidden.contains(message)
        }
    }
    /// The engine could not be searched for what is shown now (all of it, or a part): not the same
    /// as nothing found.
    public internal(set) var readFailed = false
    /// Kinds that have more than the three shown under All.
    var moreFound: Set<SearchSection.Kind> = []
    public internal(set) var isAskingServers = false
    /// The accounts the engine said it asks in the search on the servers under way, by id: none
    /// until it has said.
    var searchingAccounts: [String] = []
    /// Of those, the accounts told done, which may be told before the engine's list is taken in.
    var doneAccounts: Set<String> = []
    /// The accounts that ran out of time in the last search on the servers, by id.
    var timedOutAccounts: [String] = []
    /// The accounts whose servers could not be searched in the last search on the servers, by id.
    var failedAccounts: [String] = []

    @ObservationIgnored let limits: SearchLimits
    @ObservationIgnored let app: AppModel
    @ObservationIgnored let recents: RecentSearches
    @ObservationIgnored let debounce: Duration
    @ObservationIgnored let now: @Sendable () -> Date
    /// The deletes and moves waiting out their undo; their messages are left out.
    @ObservationIgnored let staged: PendingMail?
    @ObservationIgnored private(set) var people: [Address]
    /// Which search on the servers is under way, so an account told late for an earlier one is
    /// not taken as done with this one.
    @ObservationIgnored var askRound = 0
    /// The servers' searches asked, which are not asked again.
    @ObservationIgnored var asked: Set<MailSearchAsk> = []
    @ObservationIgnored var pending: Task<Void, Never>?
    /// The servers being asked, when they are.
    @ObservationIgnored var asking: Task<Void, Never>?
    /// Search has closed: nothing more is asked.
    @ObservationIgnored var isClosed = false
    /// A run again for changed mail is scheduled: more changes meanwhile join it.
    @ObservationIgnored var rerunWaits = false
    /// What the servers' searches brought in, let go when search closes.
    @ObservationIgnored var broughtIn: Set<String> = []
    /// The letting go under way.
    @ObservationIgnored var forgetting: Task<Void, Never>?
    @ObservationIgnored var generation = 0
    /// The recent items being read.
    @ObservationIgnored private var recentLoad: Task<Void, Never>?
    /// The people being read, for a test to wait on.
    @ObservationIgnored var peopleLoad: Task<Void, Never>?

    init(
        app: AppModel, recents: RecentSearches = RecentSearches(),
        debounce: Duration = .milliseconds(250), now: @escaping @Sendable () -> Date = { Date() },
        staged: PendingMail? = nil, limits: SearchLimits = SearchLimits()
    ) {
        self.limits = limits
        self.app = app
        self.staged = staged
        self.recents = recents
        self.debounce = debounce
        self.now = now
        people = []
        frequentPeople = []
        recentSearches = recents.all
        recentItems = []
        app.listenToMail(self)
        reloadRecentItems()
        peopleLoad = Task { [weak self] in await self?.loadPeople() }
    }

    /// The people the owner knows, from the engine (`mail.people`): the frequent ones show before
    /// typing, the rest are found by name or address.
    func loadPeople() async {
        let own = ownAddresses
        let known = await app.onEngine { client throws(ClientError) in try await client.people() } ?? []
        people = known.filter { !own.contains($0.email.lowercased()) }.map { Address(name: $0.name, email: $0.email) }
        frequentPeople = Array(people.prefix(10))
    }

    /// The owner's own addresses, lower-cased: never a person to find.
    var ownAddresses: Set<String> {
        Set(app.engineAccounts.map { $0.address.lowercased() })
    }

    /// The chips offered: a person's mail has no events.
    public var offeredChips: [SearchChip] {
        SearchChip.allCases.filter { token == nil || $0 != .events }
    }

    /// The results as groups, in the order suggestions, people, mail, events, files. Under All each
    /// group is cut to three rows and says whether there is more; under a chip it is whole.
    public var sections: [SearchSection] {
        let order: [SearchSection.Kind] = [.suggestions, .people, .messages, .events, .files]
        let capped = chip == .all && token == nil
        return order.compactMap { kind in
            let rows = results.filter { $0.kind == kind }
            guard !rows.isEmpty else { return nil }
            let shown = capped ? Array(rows.prefix(limits.all)) : rows
            let more = capped && (rows.count > limits.all || moreFound.contains(kind))
            return SearchSection(kind: kind, results: shown, hasMore: more && kind != .suggestions)
        }
    }

    /// What the list says when it has nothing to show: `failed` when the engine could not be searched.
    public enum EmptyState: Sendable { case hasResults, pressSearch, nothingAnywhere, failed }

    public var emptyState: EmptyState {
        guard results.isEmpty, !isAskingServers else { return .hasResults }
        if readFailed { return .failed }
        return submitted ? .nothingAnywhere : .pressSearch
    }

    /// The name of a folder, for the rows of a person's mail: as the folder list names it.
    public func folderName(_ id: String) -> String? {
        app.engineFolders.first { $0.id == id }.map(FolderNames.name)
    }

    private func reloadRecentItems() {
        let ids = recents.items
        let previous = recentLoad
        recentLoad = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let found = await app.onEngine { client throws(ClientError) in try await client.rows(ids) }
            recentItems = found ?? []
        }
    }

    /// Waits until the results for the current query and chip are in (for tests and the view).
    public func settled() async {
        if let asking { await asking.value }
        await resultsSettled()
        await recentLoad?.value
        await forgetting?.value
    }

    /// Waits until the results for the current query and chip are in, not for the servers.
    func resultsSettled() async {
        while let task = pending {
            await task.value
            if pending == task { break }
        }
    }

    /// The search is remembered and the servers are asked for older mail.
    public func submit() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        app.usage.signal(.searchSubmitted)
        recents.add(text)
        recentSearches = recents.all
        submitted = true
        enqueueAsk(serverAsks)
        await asking?.value
        await resultsSettled()
    }

    /// A result was opened: it is shown among the recent items next time.
    public func opened(_ id: String) {
        recents.addItem(id)
        reloadRecentItems()
        // Opened from search: it stays, so the message view has something to show.
        broughtIn.remove(id)
    }

    public func clearRecent() {
        recents.clear()
        recentSearches = []
        recentItems = []
    }

    /// Search closes: nothing more is asked, and the mail the servers' search brought in goes
    /// again (unless it was opened or a change to it still waits for the server).
    public func close() {
        isClosed = true
        pending?.cancel()
        forgetBroughtIn()
    }

    /// The person's mail is shown instead of the search; false (and nothing changes) for a person
    /// without an address, whose card opens instead.
    public func choose(_ person: SearchPerson) -> Bool {
        guard !person.emails.isEmpty else { return false }
        token = person
        direction = .from
        if chip == .events { chip = .all }
        changedAsking()
        return true
    }

    public func removeToken() {
        guard token != nil else { return }
        token = nil
        if !submitted { filter = SearchFilters() }
        schedule(after: .zero)
    }

    // MARK: - Highlighting

    /// Where the query's words start words of `text` (ignoring case and accents), in order.
    public nonisolated static func matchRanges(in text: String, query: String) -> [Range<String.Index>] {
        let words = query.split(whereSeparator: \.isWhitespace).prefix(16).map(String.init)
        var ranges: [Range<String.Index>] = []
        for word in words {
            var start = text.startIndex
            var count = 0
            while count < 100,
                let found = text.range(
                    of: word, options: [.caseInsensitive, .diacriticInsensitive], range: start..<text.endIndex) {
                count += 1
                let atWordStart =
                    found.lowerBound == text.startIndex
                    || !(text[text.index(before: found.lowerBound)].isLetter
                        || text[text.index(before: found.lowerBound)].isNumber)
                if atWordStart { ranges.append(found) }
                start = found.upperBound
            }
        }
        ranges.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for range in ranges {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// `text` with the matched words in bold.
    public nonisolated static func highlighted(_ text: String, query: String) -> AttributedString {
        var result = AttributedString(text)
        for range in matchRanges(in: text, query: query) {
            guard let lower = AttributedString.Index(range.lowerBound, within: result),
                let upper = AttributedString.Index(range.upperBound, within: result)
            else { continue }
            result[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
        }
        return result
    }
}
