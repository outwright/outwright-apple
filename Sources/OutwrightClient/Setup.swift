// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// What kind of thing a setup item is (protocol.md, Setup: an item).
public enum SetupItemKind: String, Sendable, Hashable, CaseIterable {
    case account, calendar, ownKey, contactKey, addressSettings, part
}

/// One thing a setup holds, as the owner sees it. The label is the setup's text: someone's.
public struct SetupItem: Sendable, Hashable, Decodable {
    public var kind: SetupItemKind
    public var label: String

    public init(kind: SetupItemKind, label: String) {
        self.kind = kind
        self.label = label
    }

    enum CodingKeys: String, CodingKey { case kind, label }

    public init(from decoder: any Decoder) throws {
        let item = try decoder.container(keyedBy: CodingKeys.self)
        // A kind of a newer engine is shown as a part, by its label.
        kind = SetupItemKind(rawValue: try item.decodeIfPresent(String.self, forKey: .kind) ?? "") ?? .part
        label = try item.decodeIfPresent(String.self, forKey: .label) ?? ""
    }
}

/// Why an item was not brought here.
public enum SetupSkipReason: String, Sendable, Hashable {
    case alreadyHere, notInThisBuild, failed, leftOff
}

/// An item not brought here, and why.
public struct SetupSkip: Sendable, Hashable, Decodable {
    public var item: SetupItem
    public var reason: SetupSkipReason

    public init(item: SetupItem, reason: SetupSkipReason) {
        self.item = item
        self.reason = reason
    }

    enum CodingKeys: String, CodingKey { case item, reason }

    public init(from decoder: any Decoder) throws {
        let skip = try decoder.container(keyedBy: CodingKeys.self)
        item = try skip.decode(SetupItem.self, forKey: .item)
        reason = SetupSkipReason(rawValue: try skip.decodeIfPresent(String.self, forKey: .reason) ?? "") ?? .failed
    }
}

/// What bringing a setup here did (protocol.md, Setup: a report).
public struct SetupReport: Sendable, Equatable, Decodable {
    public var added: [SetupItem]
    public var skipped: [SetupSkip]
    /// Added, but their password or token could not come along.
    public var signInAgain: [SetupItem]
    /// Added, but their Notifications switch could not be set.
    public var notificationsOff: [SetupItem]
    /// Already here without their secret: it was filled in.
    public var restored: [SetupItem]
    /// Added with saving their contacts to the phone on, which access refused turned off.
    public var phoneContactsOff: [SetupItem]
    /// Added with saving their contacts to the phone on: the phone asks for access to its Contacts.
    public var savesContactsToPhone: [SetupItem]
    /// Already here otherwise, and the other side's was taken.
    public var replaced: [SetupItem]
    /// Here and not on the other side (an own key the other device does not have): kept, no longer
    /// in use.
    public var keptHere: [SetupItem]

    public init(
        added: [SetupItem] = [], skipped: [SetupSkip] = [], signInAgain: [SetupItem] = [],
        notificationsOff: [SetupItem] = [], restored: [SetupItem] = [], phoneContactsOff: [SetupItem] = [],
        savesContactsToPhone: [SetupItem] = [], replaced: [SetupItem] = [], keptHere: [SetupItem] = []
    ) {
        self.added = added
        self.skipped = skipped
        self.signInAgain = signInAgain
        self.notificationsOff = notificationsOff
        self.restored = restored
        self.phoneContactsOff = phoneContactsOff
        self.savesContactsToPhone = savesContactsToPhone
        self.replaced = replaced
        self.keptHere = keptHere
    }

    /// Whether anything on the device changed: added, a secret filled in, or replaced.
    public var changedAnything: Bool { !added.isEmpty || !restored.isEmpty || !replaced.isEmpty }

    enum CodingKeys: String, CodingKey {
        case added, skipped, signInAgain, notificationsOff, restored, phoneContactsOff, savesContactsToPhone, replaced,
            keptHere
    }

    public init(from decoder: any Decoder) throws {
        let report = try decoder.container(keyedBy: CodingKeys.self)
        func items(_ key: CodingKeys) throws -> [SetupItem] {
            try report.decodeIfPresent([SetupItem].self, forKey: key) ?? []
        }
        added = try items(.added)
        skipped = try report.decodeIfPresent([SetupSkip].self, forKey: .skipped) ?? []
        signInAgain = try items(.signInAgain)
        notificationsOff = try items(.notificationsOff)
        restored = try items(.restored)
        phoneContactsOff = try items(.phoneContactsOff)
        savesContactsToPhone = try items(.savesContactsToPhone)
        replaced = try items(.replaced)
        keptHere = try items(.keptHere)
    }
}

/// A text in English and in Swedish, as the engine words a setup question.
public struct SetupWording: Sendable, Hashable, Decodable {
    public var english: String
    public var swedish: String

    public init(english: String, swedish: String) {
        self.english = english
        self.swedish = swedish
    }

    public static let none = SetupWording(english: "", swedish: "")

    /// In the language given by its code (`sv`; anything else is English).
    public func text(in language: String) -> String { language == "sv" ? swedish : english }

    enum CodingKeys: String, CodingKey { case english = "en", swedish = "sv" }

    public init(from decoder: any Decoder) throws {
        let wording = try decoder.container(keyedBy: CodingKeys.self)
        english = try wording.decodeIfPresent(String.self, forKey: .english) ?? ""
        swedish = try wording.decodeIfPresent(String.self, forKey: .swedish) ?? ""
    }
}

/// What a setup question asks: the list of what comes, the sending side's send, or a difference.
public enum SetupQuestionKind: Sendable, Hashable {
    /// `code` is the confirmation code the other device shows, in a direct move.
    case list, send, code, accountSecret, signature, servers
    /// A difference of a newer engine, by its name.
    case other(String)

    init(_ name: String) {
        switch name {
        case "list": self = .list
        case "send": self = .send
        case "code": self = .code
        case "accountSecret": self = .accountSecret
        case "signature": self = .signature
        case "servers": self = .servers
        default: self = .other(name)
        }
    }
}

/// Where a setup comes from, which a question names.
public enum SetupSource: String, Sendable, Hashable {
    case file, device
}

/// A question to the owner while a setup is brought here or sent (protocol.md, The setup
/// questions). Every label, address and summary is the setup's text: someone's.
public struct SetupQuestion: Sendable, Hashable, Decodable {
    public var kind: SetupQuestionKind
    public var source: SetupSource
    /// The difference's part and id; "" for the list and the send.
    public var part: String
    public var differenceID: String
    /// The address the difference is about.
    public var account: String
    /// For the list, the device the setup was made on; for the send, the receiving device.
    public var device: String
    /// For the list, when the setup was made.
    public var created: Date?
    /// The two sides of a difference, when either may be shown (never a secret).
    public var here: String
    public var there: String
    /// For the list, what comes; for the send, what would go.
    public var items: [SetupItem]
    /// For the list, the accounts switched off now, lower-cased.
    public var leftOff: [String]
    /// For the list, the titles of the parts left out: not read by this build, or unreadable.
    public var notInThisBuild: [String]
    public var unreadable: [String]
    /// For the list from another device, the accounts (lower-cased) the owner may not leave off.
    public var fixed: [String]
    public var title: SetupWording
    public var text: SetupWording
    /// The answer that takes the other side's, or brings the list here.
    public var use: SetupWording
    /// The answer that keeps this device's.
    public var keep: SetupWording

    public init(
        kind: SetupQuestionKind, source: SetupSource = .file, part: String = "", differenceID: String = "",
        account: String = "", device: String = "", created: Date? = nil, here: String = "", there: String = "",
        items: [SetupItem] = [], leftOff: [String] = [], notInThisBuild: [String] = [], unreadable: [String] = [],
        fixed: [String] = [], title: SetupWording = .none, text: SetupWording = .none,
        use: SetupWording = .none, keep: SetupWording = .none
    ) {
        self.kind = kind
        self.source = source
        self.part = part
        self.differenceID = differenceID
        self.account = account
        self.device = device
        self.created = created
        self.here = here
        self.there = there
        self.items = items
        self.leftOff = leftOff
        self.notInThisBuild = notInThisBuild
        self.unreadable = unreadable
        self.fixed = fixed
        self.title = title
        self.text = text
        self.use = use
        self.keep = keep
    }

    enum CodingKeys: String, CodingKey {
        case kind, source, part, differenceID = "id", account, device, created, here, there, items, leftOff,
            notInThisBuild, unreadable, fixed, title, text, use, keep
    }

    public init(from decoder: any Decoder) throws {
        let question = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) throws -> String { try question.decodeIfPresent(String.self, forKey: key) ?? "" }
        func wording(_ key: CodingKeys) throws -> SetupWording {
            try question.decodeIfPresent(SetupWording.self, forKey: key) ?? .none
        }
        kind = SetupQuestionKind(try question.decode(String.self, forKey: .kind))
        source = SetupSource(rawValue: try text(.source)) ?? .file
        part = try text(.part)
        differenceID = try text(.differenceID)
        account = try text(.account)
        device = try text(.device)
        created = try? Date(try text(.created), strategy: .iso8601)
        here = try text(.here)
        there = try text(.there)
        items = try question.decodeIfPresent([SetupItem].self, forKey: .items) ?? []
        leftOff = try question.decodeIfPresent([String].self, forKey: .leftOff) ?? []
        notInThisBuild = try question.decodeIfPresent([String].self, forKey: .notInThisBuild) ?? []
        unreadable = try question.decodeIfPresent([String].self, forKey: .unreadable) ?? []
        fixed = (try question.decodeIfPresent([String].self, forKey: .fixed) ?? []).map { $0.lowercased() }
        title = try wording(.title)
        self.text = try wording(.text)
        use = try wording(.use)
        keep = try wording(.keep)
    }
}

/// The owner's answer to a setup question.
public enum SetupAnswer: Sendable, Equatable {
    /// Take the other side's; for the list, bring it here with these accounts (by address) left off.
    case use(leavingOff: [String])
    /// Keep this device's (a difference).
    case keep
    /// The confirmation code the owner typed (the code question).
    case code(String)
    /// Stop: nothing is brought here or sent.
    case cancel

    public static let use = SetupAnswer.use(leavingOff: [])

    var engineAnswer: EngineAnswer {
        switch self {
        case .use(let leavingOff): EngineAnswer(text: "use", leaveOff: leavingOff)
        case .keep: EngineAnswer(text: "keep")
        case .code(let typed): EngineAnswer(text: typed)
        case .cancel: EngineAnswer(text: "cancel")
        }
    }
}

/// Answers the setup questions of one setup, one at a time.
public typealias SetupAsker = @Sendable (SetupQuestion) async -> SetupAnswer

/// A step of a direct move, told to the owner while it runs.
public enum SetupStep: Sendable, Equatable {
    /// The pairing code this side made, for the owner to show to the other device.
    case code(String)
    /// Looking for the device the code names (by the name in the code, cleaned; possibly "").
    case finding(device: String)
    /// Connected to the other device, before anything is asked or sent.
    case connected
    /// This side's setup went; the other device brings it in now.
    case sent
    /// The confirmation code this side shows, for the owner to type on the other device.
    case confirm(code: String)
    /// The other device asks for its sign-in to an account to be approved on this page (https), with
    /// the code to type there when the page does not carry it.
    case approve(page: URL, userCode: String, account: String)
    /// This side waits for its sign-in to be approved on the other device.
    case approving
}

/// A setup file made (`setup.export`): its bytes and what it holds.
public struct SetupExport: Sendable, Equatable {
    public var file: Data
    public var items: [SetupItem]
}

/// How a direct move ended on this side.
public struct SetupPairing: Sendable, Equatable, Decodable {
    /// This side sent its setup; else it received the other's.
    public var sent: Bool
    /// The other device's name, cleaned; possibly "".
    public var device: String
    /// On the sending side, whether the other device brought it in.
    public var restored: Bool
    /// On the receiving side, what was brought here.
    public var report: SetupReport?
    /// On the receiving side, how the account the kept setup is read on got its sign-in: "none",
    /// "copied", "deviceGrant" or "deviceGrantFallback"; "" from an engine that does not say.
    public var signIn: String

    enum CodingKeys: String, CodingKey { case sent, device, restored, report, signIn }

    public init(from decoder: any Decoder) throws {
        let pairing = try decoder.container(keyedBy: CodingKeys.self)
        sent = try pairing.decodeIfPresent(Bool.self, forKey: .sent) ?? false
        device = try pairing.decodeIfPresent(String.self, forKey: .device) ?? ""
        restored = try pairing.decodeIfPresent(Bool.self, forKey: .restored) ?? false
        report = try pairing.decodeIfPresent(SetupReport.self, forKey: .report)
        signIn = try pairing.decodeIfPresent(String.self, forKey: .signIn) ?? ""
    }
}

/// Why a setup failed, as the engine names it (protocol.md, Setup: a setup that fails).
public enum SetupFailure: String, Sendable, Hashable {
    case notAPassphrase, weakPassphrase, notACode, newerCode, olderCode, wrongCode, notThisWay, wrongPassphrase
    case tooLarge, unsupported, malformed
    case noNeighbours, handshakeFailed, spent, timedOut, stopped, connectionLost
}

extension ClientError {
    /// Why a setup command failed; nil for a failure no setup names (or one of a newer engine).
    public var setupFailure: SetupFailure? {
        guard case let .engine(code, _, payload) = self else { return nil }
        if let failure = payload?["failure"]?.string { return SetupFailure(rawValue: failure) }
        return code == "too_large" ? .tooLarge : nil
    }
}
