// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import CoreGraphics
import Foundation
public import Observation
public import OutwrightClient

/// One place on the alphabet index: a letter, or a dot standing for letters left out for room,
/// which jumps to one of them.
public struct IndexEntry: Hashable, Sendable {
    public let title: String
    /// The section it jumps to.
    public let letter: String
}

/// Whether a new contact has somewhere to go.
public enum ContactAddState: Equatable, Sendable {
    case canAdd
    /// No account has an address book: contacts come with an account that has them.
    case noBook
    /// Every address book there is is read-only.
    case readOnly
}

/// The Contacts tab: every contact of the chosen address books in letter sections, as the engine
/// lists them (`contacts.list`), read again when the engine says the contacts changed.
@Observable @MainActor
public final class ContactsModel {
    /// A to Z, then the Swedish letters, then everything else: the sections where the phone's own
    /// collation can't be asked (`ContactCollation`).
    public static let alphabet: [String] =
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).map { String(UnicodeScalar($0)) } + ["Å", "Ä", "Ö", "#"]

    public var searchText = "" {
        didSet { if searchText != oldValue { reload(books: false) } }
    }
    /// The address books shown, by the engine's ids; nil means all.
    public var shownBooks: Set<String>? {
        didSet { if shownBooks != oldValue { reload() } }
    }
    public private(set) var sections: [(letter: String, contacts: [ContactRow])] = []
    public private(set) var bookGroups: [(account: EngineAccount, books: [AddressBookRow])] = []
    public private(set) var failed = false
    /// Whether some account has an address book a new contact can go to, and if not, why.
    public private(set) var addState = ContactAddState.noBook
    public var canAdd: Bool { addState == .canAdd }
    /// The contact beside the list on a wide screen. When it leaves the list, the next one takes its place.
    public var selected: String?
    /// The cards pushed over the list in one column; a deleted contact's card goes.
    public var path: [String] = []
    /// The list is on screen in one column (or coming back, as a swipe back begins): the tabs show with it.
    public var isListInView = true
    /// The contacts tab has just come back: the list appearing now does so under a pushed card, not as a swipe.
    @ObservationIgnored var isTabReturning = false

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let collation: ContactCollation
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var reads = 0
    /// An observer follows the list (observe).
    @ObservationIgnored private var observing = false
    /// The section of each name sorted so far, by what the collation reads of it: a search, and
    /// clearing it, sort only names not seen before.
    @ObservationIgnored private var letters: [String: String] = [:]
    /// The most names `letters` holds; past it they are sorted again.
    private static let lettersHeld = 20_000
    /// The contacts shown, by id.
    @ObservationIgnored private var shown: [String: ContactRow] = [:]
    /// The address books last read: a search keystroke lists contacts again, not the books.
    @ObservationIgnored private var heldBooks: [AddressBookRow]?

    /// How many contacts the list shows first, read alone, while the rest is read.
    @ObservationIgnored private let firstPage: Int

    public init(app: AppModel) {
        self.app = app
        collation = .phone
        firstPage = Self.firstPageRows
    }

    init(app: AppModel, collation: ContactCollation, firstPage: Int = ContactsModel.firstPageRows) {
        self.app = app
        self.collation = collation
        self.firstPage = firstPage
    }

    /// The contacts shown first: more than a screen holds.
    static let firstPageRows = 100

    /// The index down the right edge for `height` points: the letters that have a section, thinned
    /// out to dots when each would have less than `pointsPerEntry`; none while searching.
    public func indexLetters(height: CGFloat) -> [IndexEntry] {
        guard searchText.isEmpty else { return [] }
        return Self.thinned(sections.map(\.letter), height: height)
    }

    /// The least height of one place on the index, for a finger to find it.
    static let pointsPerEntry: CGFloat = 14

    /// `letters` as they fit in `height`: all of them when they do, else evenly spaced ones (always
    /// the first and the last) with a dot between two that skipped some.
    static func thinned(_ letters: [String], height: CGFloat) -> [IndexEntry] {
        let room = height.isFinite && height > 0 ? Int(min(height / pointsPerEntry, 10_000)) : 0
        if letters.count <= room { return letters.map { IndexEntry(title: $0, letter: $0) } }
        guard let first = letters.first, room > 0 else { return [] }
        guard room >= 3, letters.count >= 2 else { return [IndexEntry(title: first, letter: first)] }
        let kept = (room + 1) / 2
        let last = letters.count - 1
        var result: [IndexEntry] = []
        var previous = 0
        for step in 0..<kept {
            let index = min(step * last / (kept - 1), last)
            if step > 0, index - previous > 1 {
                result.append(IndexEntry(title: "•", letter: letters[(previous + index) / 2]))
            }
            result.append(IndexEntry(title: letters[index], letter: letters[index]))
            previous = index
        }
        return result
    }

    /// The contact shown in the list with this id.
    public func contact(_ id: String) -> ContactRow? {
        shown[id]
    }

    /// The section a contact stands in, sorted once per name.
    private func section(of contact: ContactRow) -> String {
        let key = contact.details.familyName + "\u{1}" + contact.name
        if let known = letters[key] { return known }
        if letters.count >= Self.lettersHeld { letters = [:] }
        let letter = collation.section(contact)
        letters[key] = letter
        return letter
    }

    /// Reads the list, then again whenever the engine says the contacts changed, until the task is
    /// cancelled; one called while another observes ends at once (the app's start begins one, so the
    /// tab opens on its list).
    public func observe() async {
        guard !observing else { return }
        observing = true
        defer { observing = false }
        let updates = app.contactUpdates()
        reload()
        for await _ in updates { reload() }
    }

    /// Reads the list again from the engine, after any read under way.
    public func reload() {
        reload(books: true)
    }

    /// Reads the list again; the address books too unless `books` is false and they are held.
    private func reload(books: Bool) {
        if books { heldBooks = nil }
        let previous = loading
        reads &+= 1
        let number = reads
        loading = Task {
            await previous?.value
            guard number == reads else { return }
            await reloadNow()
        }
    }

    /// Waits for the reads under way, a read begun while it waits among them (one a newer read
    /// takes the place of returns without reading).
    func settled() async {
        while let read = loading {
            await read.value
            if loading == read { return }
        }
    }

    private func reloadNow() async {
        let books = shownBooks.map { Array($0).sorted() }
        let text = searchText
        let held = heldBooks
        if sections.isEmpty, firstPage > 0 {
            // Nothing shown yet: the first contacts at once, the rest when they are read.
            let limit = firstPage
            if let first = await app.onEngine({ client throws(ClientError) in
                try await client.firstContacts(books: books, query: text, limit: limit)
            }), !first.isEmpty {
                show(first)
            }
        }
        guard let read = await app.onEngine({ client throws(ClientError) in
            let allBooks: [AddressBookRow]
            if let held { allBooks = held } else { allBooks = try await client.addressBooks() }
            return (allBooks, try await client.contacts(books: books, query: text))
        }) else {
            failed = true
            return
        }
        let (allBooks, found) = read
        heldBooks = allBooks
        let listed = show(found)
        // A card hidden by the search or the books chosen stays; a contact gone takes its card along.
        var shownPath: [String] = []
        for id in path {
            if listed.contains(id) {
                shownPath.append(id)
                continue
            }
            // Kept while the engine can't say: only a contact it no longer has goes.
            let read = await app.onEngine { client throws(ClientError) in try await client.contact(id) }
            if read.map({ $0 != nil }) ?? true { shownPath.append(id) }
        }
        if shownPath != path { path = shownPath }
        bookGroups = app.engineAccounts.compactMap { account in
            let books = allBooks.filter { $0.account == account.id }
            return books.isEmpty ? nil : (account: account, books: books)
        }
        let writable = Set(app.engineAccounts.filter { !app.setup.isUnavailable($0) }.map(\.id))
        let takesNew = bookGroups.contains { group in
            writable.contains(group.account.id) && group.books.contains { !$0.readOnly }
        }
        addState = takesNew ? .canAdd : bookGroups.isEmpty ? .noBook : .readOnly
        failed = false
    }

    /// The contacts found shown in their letter sections, set only when it is another list (a
    /// change elsewhere draws nothing again); the ids listed.
    @discardableResult
    private func show(_ found: [ContactRow]) -> Set<String> {
        var byLetter: [String: [ContactRow]] = [:]
        for contact in found { byLetter[section(of: contact), default: []].append(contact) }
        let grouped = collation.titles.compactMap { letter in
            byLetter[letter].map { (letter: letter, contacts: $0) }
        }
        let listed = Set(found.map(\.id))
        if !grouped.elementsEqual(sections, by: { $0.letter == $1.letter && $0.contacts == $1.contacts }) {
            let before = sections.flatMap(\.contacts).map(\.id)
            sections = grouped
            PerfMarks.shown(.contacts, content: listed)
            shown = Dictionary(found.map { ($0.id, $0) }) { first, _ in first }
            selected = PaneSelection.following(selected, old: before, new: grouped.flatMap(\.contacts).map(\.id))
        }
        return listed
    }

    /// The section a contact stands in, from its family name, else its name, in `alphabet`:
    /// accents are left out but for Å, Ä and Ö.
    static func letter(of contact: ContactRow) -> String {
        let family = contact.details.familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = (family.isEmpty ? contact.name : family).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = base.lowercased().first else { return "#" }
        switch first {
        case "å": return "Å"
        case "ä": return "Ä"
        case "ö": return "Ö"
        default:
            let plain = String(first).folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            guard let scalar = plain.unicodeScalars.first, plain.unicodeScalars.count == 1, ("a"..."z").contains(scalar)
            else { return "#" }
            return plain.uppercased()
        }
    }
}
