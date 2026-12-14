// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient

/// Why a setup file is made: a backup the owner keeps (the passphrase may be copied), or a move to
/// another device (it never touches the clipboard).
public enum SetupPurpose: Sendable, Equatable {
    case backup, move
}

/// The passphrase a setup file opens with: the six words the engine made (joined by hyphens), or
/// "" when the owner chose their own, which is never shown again.
public struct SetupPassphrase: Sendable, Equatable {
    public let text: String

    public init(_ text: String) {
        self.text = text
    }

    /// Whether the owner chose it, so the engine made none.
    public var isChosen: Bool { text.isEmpty }

    /// The words, in order.
    public var words: [String] {
        text.split(whereSeparator: { $0 == "-" || $0.isWhitespace }).map(String.init)
    }

    /// The words as the owner copies them.
    public var display: String { words.joined(separator: "-") }
}

/// How making a setup file ended.
public enum ExportState: Sendable, Equatable {
    /// The file, in a temporary place until the model is dismissed, and its passphrase.
    case file(URL, SetupPassphrase)
    /// The owner did not unlock.
    case cancelled
    /// Something went wrong that may not the next time (the keychain, the disk): worth trying again.
    case failed
    /// The passphrase the owner chose is too easy to guess; nothing was made.
    case weakPassphrase
    /// Something in the setup can never go in a file (too large, or out of shape): trying again
    /// would end the same.
    case cannotBeMade
}

/// What a setup holds, before anything is added: the list the engine asks about.
public struct SetupPreview: Sendable, Equatable {
    /// The device it was made on, by the name it gave (cleaned; possibly "").
    public var device: String
    /// When it was made there; nil when the setup does not say.
    public var created: Date?
    public var items: [SetupItem]
    /// The titles of the parts this version does not read, and of those it could not read.
    public var notInThisBuild: [String]
    public var unreadable: [String]

    public init(
        device: String = "", created: Date? = nil, items: [SetupItem] = [], notInThisBuild: [String] = [],
        unreadable: [String] = []
    ) {
        self.device = device
        self.created = created
        self.items = items
        self.notInThisBuild = notInThisBuild
        self.unreadable = unreadable
    }

    init(_ list: SetupQuestion) {
        self.init(
            device: list.device, created: list.created, items: list.items, notInThisBuild: list.notInThisBuild,
            unreadable: list.unreadable)
    }
}

/// Where restoring a setup file is.
public enum RestoreState: Sendable, Equatable {
    /// What was typed did not open the file.
    public enum EntryProblem: Sendable, Equatable {
        /// Nothing, or more than a passphrase can be.
        case notTheWords
        /// Not the passphrase the file was made with.
        case wrongPassphrase
    }

    case idle
    /// The file is read; its passphrase is asked for.
    case entry(problem: EntryProblem?)
    case opening
    /// What the file holds, before anything is added.
    case preview(SetupPreview)
    case restoring
    case report(SetupReport)
    /// The file could not be read, or is not a setup file this build opens.
    case unreadable
}

/// Asking the owner to allow notifications after restored accounts came with their notices on.
public struct SetupNotices: Sendable {
    /// Whether any account notifies of new mail.
    let anyOn: @Sendable () async -> Bool
    /// Asks the owner once; later calls answer as before.
    let ask: @Sendable () async -> Bool
    /// Sets push up now for the accounts that came with their notices on, not at a later renewal.
    let pushUp: @Sendable () async -> Void

    public init(
        anyOn: @escaping @Sendable () async -> Bool, ask: @escaping @Sendable () async -> Bool,
        pushUp: @escaping @Sendable () async -> Void = {}
    ) {
        self.anyOn = anyOn
        self.ask = ask
        self.pushUp = pushUp
    }

    public static let none = SetupNotices(anyOn: { false }, ask: { false })
}

/// Asking the owner for access to the phone's Contacts after restored accounts came with saving
/// their contacts to the phone on; refused, it goes off for them.
public struct SetupPhoneContacts: Sendable {
    /// Of the accounts the engine says came with saving to the phone on, those the app saves for
    /// now (it keeps the switch on for them).
    let saving: @Sendable ([SetupItem]) async -> [SetupItem]
    /// Asks the owner for access once; true when allowed.
    let ask: @Sendable () async -> Bool
    /// Turns saving to the phone off for these accounts; returns those it is off for now. One whose
    /// switch could not be changed stays on, and its next refresh tells the owner Contacts is refused.
    let turnOff: @Sendable ([SetupItem]) async -> [SetupItem]

    public init(
        saving: @escaping @Sendable ([SetupItem]) async -> [SetupItem], ask: @escaping @Sendable () async -> Bool,
        turnOff: @escaping @Sendable ([SetupItem]) async -> [SetupItem]
    ) {
        self.saving = saving
        self.ask = ask
        self.turnOff = turnOff
    }

    public static let none = SetupPhoneContacts(saving: { _ in [] }, ask: { false }, turnOff: { _ in [] })
}
