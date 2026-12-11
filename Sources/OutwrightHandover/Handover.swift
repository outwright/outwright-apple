// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// Why the handover could not read, or remove, what the Swift engine left. A failure keeps all of
/// it for the next try.
public enum HandoverError: Error, Sendable, Equatable {
    /// The keychain cannot be read yet: the phone has not been unlocked since it started.
    case locked
    /// The old store, a part of it or the keychain could not be read.
    case unreadable
    /// What the Swift engine left could not all be removed.
    case notRemoved
}

/// A setting the engine acts on, carried from the app's own defaults.
public enum OldSetting: Sendable, Equatable {
    case bool(Bool)
    case text(String)
}

/// What the Swift engine kept of an account's copy of its contacts on the phone: whether it saved
/// them, its group, and the phone contacts it made, which the app adopts again or removes once the
/// engine has the contacts.
public struct OldPhoneContacts: Sendable, Equatable {
    /// The account's address, lower-cased.
    public var address: String
    public var saves: Bool
    public var group: String?
    public var identifiers: [String]

    public init(address: String, saves: Bool, group: String?, identifiers: [String]) {
        self.address = address
        self.saves = saves
        self.group = group
        self.identifiers = identifiers
    }
}

/// A calendar the owner chose to show or hide, or coloured, on the Swift engine: found again on the
/// engine by its account (lower case; nil for a subscribed calendar) and the address its server
/// gave it (`subscription:<key>` for a subscribed one).
public struct OldCalendarChoice: Sendable, Equatable, Codable {
    public var account: String?
    public var href: String
    /// Whether it was shown.
    public var shown: Bool
    /// The colour the owner chose for it (0xRRGGBB), if any.
    public var color: Int?

    public init(account: String?, href: String, shown: Bool, color: Int?) {
        self.account = account
        self.href = href
        self.shown = shown
        self.color = color
    }
}

/// The calendar view the owner had: whether only some calendars were shown, and each calendar
/// chosen (shown or not, or coloured).
public struct OldCalendarView: Sendable, Equatable, Codable {
    /// Only the calendars `shown` showed; false: every calendar showed.
    public var someShown: Bool
    public var calendars: [OldCalendarChoice]

    public init(someShown: Bool, calendars: [OldCalendarChoice]) {
        self.someShown = someShown
        self.calendars = calendars
    }
}

/// What the Swift engine held that the engine takes over: a setup file of its accounts, calendars,
/// keys and certificates (sealed with `passphrase`, for `setup.import` in its handover mode), the
/// settings the engine acts on, the push registry (`push.import_registry`'s JSON; nil when there is
/// none), and the phone contacts' records. Messages, the outbox and the rest are not carried.
public struct OldSetup: Sendable {
    public var file: Data
    public var passphrase: String
    /// By the engine's setting key.
    public var settings: [String: OldSetting]
    public var push: Data?
    /// How many accounts the file carries.
    public var accounts: Int
    public var phoneContacts: [OldPhoneContacts]
    /// The owner's favourite folders, set once the engine has the folders.
    public var favorites: [OldFavorite] = []
    /// Where each sender's mail always goes, by address (lower case).
    public var senderOverrides: [String: OldFocus] = [:]
    /// The calendars shown and coloured, found again once the engine has the calendars; nil when
    /// the owner chose none.
    public var calendarView: OldCalendarView?
}

/// Reads what the Swift engine left on an upgraded phone, and removes it once the engine has it.
public protocol OldSetupReading: Sendable {
    /// What the Swift engine left; nil when it left nothing (a new install, or the handover done).
    func readOldSetup() throws(HandoverError) -> OldSetup?
    /// Removes the old store, its parts' files and the Swift engine's keychain items (the App
    /// Attest key id stays: the relay knows the device by it).
    func removeOldSetup() throws(HandoverError)
}

/// Where the Swift engine kept its files: the store in the app group's container (moved there
/// from Application Support; a build without an app group kept it in Application Support), the
/// push registry beside it, the closed parts' files in Application Support.
public struct HandoverPlaces: Sendable {
    public var applicationSupport: URL
    public var container: URL?

    public init(applicationSupport: URL, container: URL?) {
        self.applicationSupport = applicationSupport
        self.container = container
    }

    /// The store files, the container's first.
    var stores: [URL] {
        ([container, applicationSupport].compactMap { $0 }).map { $0.appendingPathComponent("mail.sqlite") }
    }

    /// The push files the Swift engine kept in the container.
    var pushFiles: [URL] {
        guard let container else { return [] }
        return ["push-registry.json", "push-watermarks.json", "push-notices.json"].map {
            container.appendingPathComponent($0)
        }
    }

    var registry: URL? { container?.appendingPathComponent("push-registry.json") }
}

/// The handover: the one frozen remnant of the Swift engine, which reads its store, keychain items
/// and push registry once (no sync, no protocol) and writes them as a setup file in the format of
/// `SETUP_FILE.md`, as the Swift engine's own setup parts wrote it. A build adds its closed parts.
public struct Handover: OldSetupReading {
    let places: HandoverPlaces
    let keychain: any OldKeychain
    /// The Swift app's Focused Inbox switch and default account, read from its defaults.
    let focusedInbox: Bool?
    let defaultAccount: String?
    /// The calendars shown (nil: all) and the colours chosen, by the Swift store's numbers.
    let shownCalendars: [Int64]?
    let calendarColors: [Int64: Int]
    let parts: [any OldSetupPart]
    let oauthClientIDs: [String: String]
    let device: String

    /// `names`: the keychain services the Swift engine kept its items under in this build;
    /// `oauthClientIDs`: the client id each OAuth provider of this build signs in with (a refresh
    /// token is carried with it); `device`: the phone's name, as a setup file names its maker.
    public init(
        places: HandoverPlaces, keychain: any OldKeychain = SystemKeychain(), names: OldKeychainNames,
        defaults: UserDefaults = .standard, parts: [any OldSetupPart] = [], oauthClientIDs: [String: String] = [:],
        device: String = "iPhone"
    ) {
        self.places = places
        self.keychain = NamedOldKeychain(base: keychain, names: names)
        focusedInbox = defaults.object(forKey: "focusedInbox") as? Bool
        defaultAccount = defaults.string(forKey: "defaultAccount")
        shownCalendars = (defaults.array(forKey: "shownCalendars") as? [NSNumber])?.map(\.int64Value)
        var colors: [Int64: Int] = [:]
        for (key, value) in defaults.dictionary(forKey: "calendarColors") ?? [:] {
            guard let number = Int64(key), let color = value as? NSNumber else { continue }
            colors[number] = color.intValue & 0xFF_FFFF
        }
        calendarColors = colors
        self.parts = parts
        self.oauthClientIDs = oauthClientIDs
        self.device = device
    }

    /// The handover's file never leaves the process and its passphrase is made for it: the least
    /// Argon2 the format takes.
    static let sealing = Argon2Parameters(passes: 1, lanes: 1, memoryExponent: 3)

    public func readOldSetup() throws(HandoverError) -> OldSetup? {
        guard let path = places.stores.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            return nil
        }
        let store = try OldStore(path: path)
        let accounts = try store.accounts()
        let registry = OldPushRegistry(file: places.registry, keychain: keychain)
        let pushed = try registry.accountsWithPush()
        let context = OldSetupContext(
            accounts: accounts.map { OldSetupContext.Account(id: $0.id, email: $0.email) },
            applicationSupport: places.applicationSupport, keychain: keychain)
        var contents: [String: SetupBundle.Part] = [:]
        contents["accounts"] = SetupBundle.Part(
            version: 1, title: "Accounts",
            content: try OldAccountsPart.export(
                accounts, notifying: try store.notifyingAccounts().union(pushed), keychain: keychain,
                clientIDs: oauthClientIDs))
        contents["subscriptions"] = SetupBundle.Part(
            version: 1, title: "Subscribed calendars",
            content: try OldSubscriptionsPart.export(try store.subscriptions(), keychain: keychain))
        for part in parts {
            contents[part.name] = SetupBundle.Part(
                version: part.version, title: part.title, content: try part.export(context))
        }
        let bundle = SetupBundle(created: Date(), device: device, parts: contents)
        let file: Data
        let passphrase: Passphrase
        do throws(SetupError) {
            passphrase = try Passphrase.generate()
            file = try bundle.sealed(passphrase: passphrase, parameters: Self.sealing)
        } catch {
            throw .unreadable
        }
        return OldSetup(
            file: file, passphrase: passphrase.display, settings: settings(accounts),
            push: try registry.handed(accounts: accounts.map(\.id)), accounts: accounts.count,
            phoneContacts: try store.phoneContacts(accounts), favorites: try store.favorites(accounts),
            senderOverrides: try store.senderOverrides(), calendarView: calendarView(try store.calendars(), accounts))
    }

    /// The calendars the owner showed and coloured, by where they are: only those of the accounts
    /// carried, or subscribed. Nil when the owner chose nothing.
    func calendarView(_ places: [Int64: OldCalendarPlace], _ accounts: [OldAccount]) -> OldCalendarView? {
        guard shownCalendars != nil || !calendarColors.isEmpty else { return nil }
        let carried = Set(accounts.map { $0.id.lowercased() })
        let shown = shownCalendars.map(Set.init)
        var choices: [OldCalendarChoice] = []
        for (number, place) in places.sorted(by: { $0.key < $1.key }) {
            guard place.account.map(carried.contains) ?? true else { continue }
            let color = calendarColors[number]
            let isShown = shown?.contains(number) ?? true
            guard shown != nil || color != nil else { continue }
            choices.append(OldCalendarChoice(account: place.account, href: place.href, shown: isShown, color: color))
        }
        return OldCalendarView(someShown: shown != nil, calendars: choices)
    }

    /// The settings the engine acts on that the Swift app kept in its defaults: Focused, and the
    /// default account when it is one of the accounts carried (by the engine's id, lower case).
    func settings(_ accounts: [OldAccount]) -> [String: OldSetting] {
        var settings: [String: OldSetting] = ["focused": .bool(focusedInbox ?? true)]
        if let chosen = defaultAccount,
            let account = accounts.first(where: { $0.id.caseInsensitiveCompare(chosen) == .orderedSame }) {
            settings["default_account"] = .text(account.id.lowercased())
        }
        return settings
    }

    public func removeOldSetup() throws(HandoverError) {
        var files: [URL] = []
        for store in places.stores {
            files += ["", "-journal", "-wal", "-shm"].map { URL(fileURLWithPath: store.path + $0) }
        }
        files += places.pushFiles
        for part in parts {
            files += part.files(in: places.applicationSupport)
        }
        // The keychain first: its items are the secrets, and a store left behind is read again. The
        // items of a closed part this build does not hand over (its keys, its certificates) stay,
        // as its files do, for a build that does, and so does an item a part could not carry.
        let handed = Set(parts.map(\.keychainPrefix))
        let kept = OldKeychainServices.partPrefixes.filter { !handed.contains($0) }
        var uncarried: Set<String> = []
        for part in parts {
            uncarried.formUnion(try part.uncarriedItems(in: places.applicationSupport, keychain: keychain))
        }
        try keychain.removeAll(service: OldKeychainServices.engine, except: uncarried, keepingPrefixes: kept)
        try keychain.removeAll(
            service: OldKeychainServices.push, except: [OldKeychainServices.attestKey], keepingPrefixes: [])
        var failed = false
        for file in files where FileManager.default.fileExists(atPath: file.path) {
            do { try FileManager.default.removeItem(at: file) } catch { failed = true }
        }
        if failed { throw .notRemoved }
    }
}
