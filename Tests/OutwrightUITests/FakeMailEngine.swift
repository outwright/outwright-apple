// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes

@testable import OutwrightUI

/// The engine's mail for the screens' tests, held in memory and answered over a `ScriptedEngine`
/// as `protocol.md` has the mail commands: just enough of each command for the lists
/// to be driven, and nothing the engine decides beyond what a test sets.
actor FakeMailEngine {
    struct Message: Sendable {
        var id: String
        var thread: String
        var account: String
        var folder: String
        var date: Date
        var from: String
        var to: String
        var subject: String
        var unread = true
        var flagged = false
        var attachments = false
        var focus: MailFocus = .focused
        var invitation = false
        var protected = false
    }

    /// A message's body as `mail.read` gives it: its text, its HTML, its parts and what opening
    /// it found (`decryption`, `signature`, … as protocol.md has them).
    struct Body: Sendable {
        var text = "Hello"
        var html: String?
        var parts: [Part] = []
        var subject: String?
        /// Who the owner's copy names as Bcc.
        var bcc: [String] = []
        var protection: [String: JSONValue] = [:]
        /// `pictures_allowed` as a test sets it, whatever the list says; nil: as the engine has it.
        var picturesAllowed: Bool?
        /// Shown from its parts, its whole message still to come (`from_parts`).
        var fromParts = false
        /// The message is marked phishing (`phishing`).
        var phishing = false
        /// How it offers to leave its list (`unsubscribe`): its kind, list and page.
        var unsubscribe: Unsubscribe?
    }

    struct Unsubscribe: Sendable {
        var kind: String
        var list: String
        var link: String?
        var done = false
        var key = "news.example.org"
    }

    struct Part: Sendable {
        var name: String
        var type = "application/pdf"
        var data = Data("%PDF".utf8)
        var contentID: String?
        var calendar = false
    }

    struct Account: Sendable {
        var id: String
        var address: String
    }

    private(set) var accounts: [Account] = []
    /// The accounts' settings, push and journal as the engine has them.
    var accountsFake = FakeAccounts()
    private(set) var folders: [MailFolder] = []
    private(set) var messages: [Message] = []
    /// Mail the servers hold that is not listed yet: what `mail.fetch_older` and a server search
    /// bring in.
    private var onServers: [Message] = []
    /// What a server search brought in, which `mail.forget_found` lets go again (the engine lets
    /// go only such mail: older than what a folder's sync holds).
    private var broughtIn: Set<String> = []
    private var numbers = 0
    /// Commands that fail with this code, by name.
    private var failing: [String: String] = [:]
    /// Messages whose change fails with this code, by id.
    private var failingMessages: [String: String] = [:]
    /// Files of messages, by message id: name and size.
    private var files: [String: [(String, Int)]] = [:]
    /// Words `mail.suggest` completes with.
    var vocabulary: [String] = []
    /// Runs before `sync.refresh` answers.
    private var onRefresh: (@Sendable () async -> Void)?
    /// The bodies `mail.read` gives, by message id; one not set reads as plain "Hello".
    private var bodies: [String: Body] = [:]
    /// The invitations `calendar.invitation` gives, by message id.
    private var invitations: [String: JSONValue] = [:]
    /// The calendar and the subscribed calendars, as the calendar commands answer them.
    var calendar = FakeCalendar()
    /// The contacts and address books, as the contact commands answer them.
    var contacts = FakeContacts()
    /// The commands held unanswered until `release`, by name: which requests, and how many more.
    private var holding: [String: Holding] = [:]
    /// The requests held now, by command, and those waiting for one to be held.
    private var held: [String: [CheckedContinuation<Void, Never>]] = [:]

    struct Holding {
        var times: Int
        var when: @Sendable (CommandRequest) -> Bool
    }
    /// The changes waiting for the server `mail.pending` answers, as its rows.
    private var pending: [JSONValue] = []
    /// `mail.pending_discard` fails with this code (`not_found`: the send left already); nil takes it back.
    var discardFailure: String?
    /// The downloads `mail.attachment` offered, by name: their bytes.
    private var downloads: [String: Data] = [:]
    /// The accounts whose folder change waits for the server, as `mail.folder_changes` answers.
    private(set) var foldersWaiting: Set<String> = []
    /// Whether a folder change made waits for the server until `takeFolderChanges`.
    var folderChangesWait = false
    /// The refusals `mail.folder_changes` answers, as its rows.
    private var refusals: [JSONValue] = []
    /// The messages the server holds in each folder, which a delete's `owner_choice` reports;
    /// a folder not set is one the server couldn't be asked about.
    private var serverCounts: [String: Int] = [:]
    /// The deletes the owner said yes to.
    private(set) var chosenDeletes: [String] = []
    /// The new mail `mail.new_notices` claims next, by account: answered once.
    var newNotices: [String: [JSONValue]] = [:]
    /// Whether `mail.search` answers pages of nothing that each name a next one (up to a thousand,
    /// so a client that never stops still ends).
    private var endlessSearch = false
    private var endlessPagesServed = 0
    /// The accounts a search on the servers says ran out of time (`timed_out`).
    private var searchTimedOut: [String] = []
    /// The accounts a search on the servers says could not be searched (`failed`).
    private var searchFailed: [String] = []
    /// The senders whose pictures are downloaded without asking (`mail.allow_pictures`): addresses
    /// and domains, lowercased.
    private(set) var pictureSenders: [String] = []

    /// A sender blocked on an account (`mail.block`): their mail goes to Junk.
    struct Blocked: Sendable, Equatable {
        var account: String
        var address: String
        var blockedAt: Date
    }

    /// The blocked senders, in the order blocked.
    private(set) var blocked: [Blocked] = []

    /// Blocks `address` on `account`, as another device did.
    func block(_ address: String, on account: String, at date: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        blocked.append(Blocked(account: account, address: address.lowercased(), blockedAt: date))
    }

    // MARK: - Making the mail

    /// A change waiting for the server, of `kind` (`send`, `setFlagged`, …).
    func addPending(_ account: String, kind: String, message: String? = nil, attempts: Int = 0) {
        var row: [String: JSONValue] = [
            "id": .string("p\(pending.count + 1)"), "account": .string(account), "kind": .string(kind),
            "attempts": .number(Double(attempts))
        ]
        if let message { row["message"] = .string(message) }
        pending.append(.object(row))
    }

    @discardableResult
    func addAccount(_ address: String) -> String {
        let id = UUID().uuidString.lowercased()
        accounts.append(Account(id: id, address: address))
        accountsFake.added(id, address)
        for kind in MailFolderKind.allCases where kind != .other {
            addFolder(id, kind == .inbox ? "INBOX" : kind.rawValue.capitalized, kind: kind)
        }
        return id
    }

    /// The accounts the account commands added or removed, with their folders.
    private func syncAccounts() {
        for gone in accounts where accountsFake.account(gone.id) == nil {
            accounts.removeAll { $0.id == gone.id }
            folders.removeAll { $0.account == gone.id }
            messages.removeAll { $0.account == gone.id }
        }
        for new in accountsFake.list where !accounts.contains(where: { $0.id == new.id }) {
            accounts.append(Account(id: new.id, address: new.address))
            for kind in MailFolderKind.allCases where kind != .other {
                addFolder(new.id, kind == .inbox ? "INBOX" : kind.rawValue.capitalized, kind: kind)
            }
        }
    }

    /// Changes the engine's accounts, settings, push or journal.
    @discardableResult
    func changeAccounts<Answer: Sendable>(_ body: @Sendable (inout FakeAccounts) -> Answer) -> Answer {
        let answer = body(&accountsFake)
        syncAccounts()
        return answer
    }

    /// The answer to a settings control request.
    func settingsAnswer(_ request: JSONValue) -> JSONValue {
        accountsFake.settingsAnswer(request)
    }

    /// The account is gone from the engine, with its folders and mail.
    func removeAccount(_ id: String) {
        accounts.removeAll { $0.id == id }
        accountsFake.removed(id)
        folders.removeAll { $0.account == id }
        messages.removeAll { $0.account == id }
    }

    @discardableResult
    func addFolder(_ account: String, _ name: String, kind: MailFolderKind = .other, parent: String? = nil)
        -> String {
        numbers += 1
        let id = "f\(numbers)"
        folders.append(MailFolder(id: id, account: account, name: name, parent: parent, kind: kind))
        return id
    }

    /// The folder is gone from the engine, as when it was deleted on another device.
    func removeFolder(_ id: String) {
        folders.removeAll { $0.id == id }
    }

    /// The account has no folders at all (a server that lists none).
    func removeFolders(of account: String) {
        folders.removeAll { $0.account == account }
    }

    func folder(_ account: String, _ kind: MailFolderKind) -> String {
        folders.first { $0.account == account && $0.kind == kind }?.id ?? ""
    }

    /// A message in the account's folder of `kind`, a minute after the last; its thread its own
    /// unless named.
    @discardableResult
    func add(
        _ account: String, _ kind: MailFolderKind = .inbox, subject: String = "Hej", thread: String? = nil,
        from: String = "bo@example.org", to: String? = nil, date: Date? = nil, unread: Bool = true,
        flagged: Bool = false, focus: MailFocus = .focused, onServer: Bool = false
    ) -> String {
        numbers += 1
        let id = "m\(numbers)"
        let message = Message(
            id: id, thread: thread ?? "t\(numbers)", account: account, folder: folder(account, kind),
            date: date ?? Date(timeIntervalSince1970: 1_800_000_000 + Double(numbers) * 60), from: from,
            to: to ?? accounts.first { $0.id == account }?.address ?? "", subject: subject, unread: unread, flagged: flagged, focus: focus)
        if onServer { onServers.append(message) } else { messages.append(message) }
        return id
    }

    func attach(_ message: String, name: String, size: Int = 100) {
        files[message, default: []].append((name, size))
        if let index = messages.firstIndex(where: { $0.id == message }) { messages[index].attachments = true }
    }

    func setBody(_ id: String, _ body: Body) {
        bodies[id] = body
        if let index = messages.firstIndex(where: { $0.id == id }) {
            if !body.parts.isEmpty { messages[index].attachments = true }
            if !body.protection.isEmpty { messages[index].protected = true }
        }
    }

    /// The calendar commands that change what a message's card shows, answered here first.
    static let cardCommands: Set<String> = ["calendar.respond", "calendar.accept_proposal", "calendar.decline_proposal"]

    func setInvitation(_ message: String, _ invitation: JSONValue) {
        invitations[message] = invitation
        if let index = messages.firstIndex(where: { $0.id == message }) { messages[index].invitation = true }
    }

    func setEvents(_ events: [JSONValue], calendars: [JSONValue]) {
        calendar.events = events.compactMap { if case .object(let row) = $0 { row } else { nil } }
        calendar.calendars = calendars.compactMap { if case .object(let row) = $0 { row } else { nil } }
    }

    /// What a search on the servers finds in one account, brought in as the engine brings in an
    /// account's finds as it answers, before the search's own answer: their ids.
    func bringIn(_ params: [String: String], account: String) -> [String] {
        let found = searchedOnServers(params).filter { $0.account == account }.map(\.id)
        messages += onServers.filter { found.contains($0.id) }
        onServers.removeAll { found.contains($0.id) }
        broughtIn.formUnion(found)
        return found
    }

    /// Holds the command's next `times` requests that `when` picks unanswered until `release`: a test
    /// drives what overtakes them, with no clock.
    func hold(_ command: String, times: Int = 1, when: @escaping @Sendable (CommandRequest) -> Bool = { _ in true }) {
        holding[command] = Holding(times: times, when: when)
    }

    /// Answers once a request of the command is held.
    /// Throws `WaitRanOut` when none is held within the tests' hang guard.
    func whenHeld(_ command: String, fileID: String = #fileID, line: Int = #line) async throws {
        try await waitUntilAsync("a request of \(command) held", fileID: fileID, line: line) {
            !(self.held[command]?.isEmpty ?? true)
        }
    }

    /// Lets the command's held requests answer, and holds no more of it.
    func release(_ command: String) {
        holding[command] = nil
        for waiting in held.removeValue(forKey: command) ?? [] { waiting.resume() }
    }

    private func holdIfAsked(_ request: CommandRequest) async {
        guard var hold = holding[request.command], hold.times > 0, hold.when(request) else { return }
        hold.times -= 1
        holding[request.command] = hold
        await withCheckedContinuation { continuation in
            held[request.command, default: []].append(continuation)
        }
    }

    /// Changes the calendar as a test needs.
    @discardableResult
    func changeCalendar<Answer: Sendable>(_ body: @Sendable (inout FakeCalendar) -> Answer) -> Answer {
        body(&calendar)
    }

    /// Changes the contacts as a test needs.
    @discardableResult
    func changeContacts<Answer: Sendable>(_ body: @Sendable (inout FakeContacts) -> Answer) -> Answer {
        body(&contacts)
    }

    func setDiscardFailure(_ code: String?) {
        discardFailure = code
    }

    func setFolderChangesWait(_ wait: Bool) {
        folderChangesWait = wait
    }

    /// The server took every folder change waiting.
    func takeFolderChanges() {
        foldersWaiting = []
    }

    func addRefusal(_ id: String, account: String, name: String, gaveUp: Bool = false) {
        refusals.append(.object([
            "id": .string(id), "account": .string(account), "name": .string(name), "gave_up": .bool(gaveUp)
        ]))
    }

    func setServerCount(_ folder: String, _ count: Int) {
        serverCounts[folder] = count
    }

    /// `mail.search` answers empty pages that each name a next one from now on.
    func searchEndlessly() {
        endlessSearch = true
    }

    /// A search on the servers says from now on that `accounts` ran out of time.
    func timeOutSearches(_ accounts: [String]) {
        searchTimedOut = accounts
    }

    /// A search on the servers says from now on that `accounts` could not be searched.
    func failSearches(_ accounts: [String]) {
        searchFailed = accounts
    }

    func fail(_ command: String, code: String = "server_failed") {
        failing[command] = code
    }

    func succeed(_ command: String) {
        failing[command] = nil
    }

    /// A change of this message answers its outcome `failed` with `code`; the others go ahead.
    func failChange(of message: String, code: String) {
        failingMessages[message] = code
    }

    func whenRefreshed(_ body: @escaping @Sendable () async -> Void) {
        onRefresh = body
    }

    func message(_ id: String) -> Message? {
        messages.first { $0.id == id }
    }

    func setUnread(_ id: String, _ unread: Bool) {
        if let index = messages.firstIndex(where: { $0.id == id }) { messages[index].unread = unread }
    }

    func setFlagged(_ id: String, _ flagged: Bool) {
        if let index = messages.firstIndex(where: { $0.id == id }) { messages[index].flagged = flagged }
    }

    func setNewNotices(_ account: String, _ notices: [JSONValue]) {
        newNotices[account] = notices
    }

    /// The engine this one answers through, which it broadcasts on.
    private var scripted: ScriptedEngine?

    func answering(through engine: ScriptedEngine) { scripted = engine }

    /// A switch of push carried out behind its answer: told on its way, then (once a test lets the
    /// `push.outcome` it holds go) how it ended.
    private func carryOutPush(_ id: String, enabling: Bool) async {
        await scripted?.broadcast("push", pushPayload(id, "pending"))
        await holdIfAsked(CommandRequest(command: "push.outcome"))
        let outcome = accountsFake.pushOutcome(id, enabling: enabling)
        await scripted?.broadcast("push", pushPayload(id, outcome.state, code: outcome.code))
    }

    /// A `push` broadcast, as the engine sends one: the account's state, and a failure's code.
    func broadcastPush(_ id: String, _ state: String, code: String? = nil) async {
        await scripted?.broadcast("push", pushPayload(id, state, code: code))
    }

    /// A `fault` broadcast, as the engine sends one when it finds a fault of ours.
    func broadcastFault(kind: String, detail: String) async {
        await scripted?.broadcast("fault", .object(["kind": .string(kind), "detail": .string(detail)]))
    }

    private func pushPayload(_ id: String, _ state: String, code: String? = nil) -> JSONValue {
        var entry: [String: JSONValue] = ["id": .string(id), "state": .string(state)]
        if let code { entry["code"] = .string(code) }
        return .object(["accounts": .array([.object(entry)])])
    }

    func setPush(_ account: String, enabled: Bool, coversFolders: Bool = true) {
        accountsFake.pushOffered = true
        accountsFake.push[account, default: FakeAccounts.Push()].enabled = enabled
        accountsFake.push[account, default: FakeAccounts.Push()].folders = coversFolders
    }

    /// The folder's alerts as the engine holds them, set without the app asking.
    func setAlerts(_ folder: String, _ on: Bool) {
        if let index = folders.firstIndex(where: { $0.id == folder }) { folders[index].alerts = on }
    }

    func setVocabulary(_ words: [String]) {
        vocabulary = words
    }

    func remove(_ id: String) {
        messages.removeAll { $0.id == id }
    }

    func setFocus(_ id: String, _ focus: MailFocus) {
        if let index = messages.firstIndex(where: { $0.id == id }) { messages[index].focus = focus }
    }

    func moveTo(_ id: String, folder: String) {
        if let index = messages.firstIndex(where: { $0.id == id }) { messages[index].folder = folder }
    }

    // MARK: - Answering

    /// The script a `ScriptedEngine` answers with.
    nonisolated var script: ScriptedEngine.Script {
        { request, chosen in await self.answer(request, chosen: chosen) }
    }

    func answer(_ request: CommandRequest, chosen: Bool = false) async -> [JSONValue] {
        if let code = failing[request.command] { return [ScriptedEngine.error(code)] }
        let params = request.params
        await holdIfAsked(request)
        if !Self.cardCommands.contains(request.command), let answered = calendar.answer(request, chosen: chosen) {
            return answered
        }
        if let answered = contacts.answer(request) {
            return answered
        }
        accountsFake.sendsTried = Set(pending.compactMap { row in
            guard row["kind"]?.string == "send", case .number(let attempts)? = row["attempts"], attempts > 0 else {
                return nil
            }
            return row["account"]?.string
        })
        if let answered = accountsFake.answer(request, chosen: chosen) {
            // An account the engine added or removed has its folders, or none.
            syncAccounts()
            let switches = accountsFake.takePendingPush()
            if !switches.isEmpty { Task { for (id, on) in switches { await self.carryOutPush(id, enabling: on) } } }
            return answered
        }
        switch request.command {
        case "sync.zone_changed": return result(["zone": .string(params["zone"] ?? "")])
        case "sync.refresh":
            await onRefresh?()
            return result(["accounts": .array([])])
        case "mail.folders":
            let shown = folders.filter { params["account"] == nil || $0.account == params["account"] }
            return result(["folders": .array(shown.map(folderJSON))])
        case "mail.list": return list(params, cursor: request.cursor)
        case "mail.unread_count":
            let inboxes = Set(folders.filter { $0.kind == .inbox }.map(\.id))
            return result(["unread": .number(Double(messages.filter { inboxes.contains($0.folder) && $0.unread }.count))])
        case "mail.thread": return thread(params)
        case "mail.rows":
            let ids = (params["ids"] ?? "").split(separator: ",").map(String.init)
            return result(["messages": .array(ids.compactMap { id in messages.first { $0.id == id }.map { row($0) } })])
        case "mail.search": return search(params, cursor: request.cursor)
        case "mail.files":
            let found = searched(params).filter { files[$0.id] != nil }
            let hits = found.flatMap { message in
                (files[message.id] ?? []).enumerated().map { index, file in
                    JSONValue.object([
                        "message": row(message), "index": .number(Double(index)), "name": .string(file.0),
                        "type": .string("application/pdf"), "size": .number(Double(file.1))
                    ])
                }
            }
            return result(["files": .array(Array(hits.prefix(min(50, Int(params["limit"] ?? "") ?? 50))))])
        case "mail.suggest":
            let word = (params["text"] ?? "").lowercased()
            return result(["words": .array(vocabulary.filter { $0.hasPrefix(word) && $0 != word }.map(JSONValue.string))])
        case "mail.mark", "mail.move", "mail.archive", "mail.delete", "mail.report", "mail.block":
            return change(request.command, params)
        case "mail.blocked":
            return result(["senders": .array(blocked.map { entry in
                .object([
                    "account": .string(entry.account), "address": .string(entry.address),
                    "blockedAt": .string(entry.blockedAt.formatted(.iso8601))
                ])
            })])
        case "mail.unblock":
            let address = (params["address"] ?? "").lowercased()
            blocked.removeAll { $0.account == params["account"] && $0.address == address }
            return result([:])
        case "mail.forget_found":
            let ids = (params["ids"] ?? "").split(separator: ",").map(String.init).filter { broughtIn.contains($0) }
            let gone = messages.filter { ids.contains($0.id) }
            messages.removeAll { ids.contains($0.id) }
            onServers += gone
            broughtIn.subtract(ids)
            return result(["forgotten": .array(gone.map { .string($0.id) })])
        case "mail.mark_all_read":
            var marked = 0
            for index in messages.indices where messages[index].unread && inList(messages[index], folder: params["folder"]) {
                messages[index].unread = false
                marked += 1
            }
            return result(["marked": .number(Double(marked))])
        case "mail.fetch_older":
            // One message at a time, the newest the servers hold; more while they hold others.
            let folder = params["folder"]
            let older = onServers.filter { inList($0, folder: folder) }.sorted { $0.date > $1.date }
            if let newest = older.first {
                onServers.removeAll { $0.id == newest.id }
                messages.append(newest)
            }
            return result(["more": .bool(older.count > 1)])
        case "mail.unsubscribe":
            guard let id = params["id"], let message = messages.first(where: { $0.id == id }),
                var leave = bodies[id]?.unsubscribe, leave.kind != "link", !leave.done
            else { return [ScriptedEngine.error("resolve_failed")] }
            for other in messages where other.account == message.account && bodies[other.id]?.unsubscribe?.key == leave.key {
                bodies[other.id]?.unsubscribe?.done = true
            }
            leave.done = true
            return result(Self.unsubscribeJSON(leave).objectMembers)
        case "mail.read":
            guard let message = messages.first(where: { $0.id == params["id"] }) else {
                return [ScriptedEngine.error("not_found")]
            }
            return result(["messages": .array([read(message)])])
        case "mail.attached":
            // An attached message is set as the body of its own id: the message's, a dot, its number.
            let id = (params["id"] ?? "") + "." + (params["index"] ?? "")
            guard let body = bodies[id] else { return [ScriptedEngine.error("not_found")] }
            return result(["messages": .array([attached(id, body)])])
        case "mail.attachment":
            let body = bodies[params["id"] ?? ""] ?? Body()
            guard let index = Int(params["index"] ?? ""), body.parts.indices.contains(index) else {
                return [ScriptedEngine.error("not_found")]
            }
            let part = body.parts[index]
            var answer: [String: JSONValue] = [
                "id": .string(params["id"] ?? ""), "index": .number(Double(index)), "name": .string(part.name),
                "type": .string(part.type), "size": .number(Double(part.data.count)), "data": .string("")
            ]
            if part.data.count > Self.piece {
                let download = "d\(downloads.count + 1)"
                downloads[download] = part.data
                answer["download"] = .string(download)
            } else {
                answer["data"] = .string(part.data.base64EncodedString())
            }
            return result(answer)
        case "transfer.download":
            guard let data = downloads[params["download"] ?? ""] else { return [ScriptedEngine.error("not_found")] }
            let offset = min(max(Int(params["offset"] ?? "") ?? 0, 0), data.count)
            let piece = data.subdata(in: offset..<min(offset + Self.piece, data.count))
            if offset + piece.count >= data.count { downloads[params["download"] ?? ""] = nil }
            return result([
                "data": .string(piece.base64EncodedString()), "offset": .number(Double(offset)),
                "size": .number(Double(data.count))
            ])
        case "mail.focus":
            guard let to = params["to"].flatMap(MailFocus.init(rawValue:)),
                let sender = messages.first(where: { $0.id == params["message"] })?.from ?? params["sender"]
            else { return [ScriptedEngine.error("not_found")] }
            var moved = 0
            for index in messages.indices where messages[index].from.lowercased() == sender.lowercased() {
                if messages[index].focus != to { moved += 1 }
                messages[index].focus = to
            }
            return result(["moved": .number(Double(moved))])
        case "mail.picture_senders":
            return result(["senders": .array(pictureSenders.sorted().map { sender in
                var entry: [String: JSONValue] = ["sender": .string(sender)]
                if let shown = Self.shown[sender] { entry["shown"] = .string(shown) }
                return .object(entry)
            })])
        case "mail.allow_pictures":
            let from = messages.first { $0.id == params["message"] }?.from.lowercased()
            let domain = from.flatMap { $0.split(separator: "@").last.map(String.init) }
            guard let sender = params["domain"] == "yes" ? domain : from ?? params["sender"]?.lowercased(), !sender.isEmpty
            else { return [ScriptedEngine.error("not_found")] }
            if !pictureSenders.contains(sender) { pictureSenders.append(sender) }
            return result(["sender": .string(sender)])
        case "mail.forget_pictures":
            let sender = (params["sender"] ?? "").lowercased()
            pictureSenders.removeAll { $0 == sender }
            return result(["sender": .string(sender)])
        case "calendar.invitation":
            guard let invitation = invitations[params["message"] ?? ""] else { return [ScriptedEngine.error("not_found")] }
            return result(["invitation": invitation])
        case "calendar.respond":
            let answered = ["accept": "accepted", "tentative": "tentative", "decline": "declined"][params["answer"] ?? ""]
            for (message, invitation) in invitations {
                guard case .object(var members) = invitation, case .object(var event)? = members["event"],
                    event["id"]?.string == params["id"]
                else { continue }
                event["response"] = .string(answered ?? "")
                members["event"] = .object(event)
                invitations[message] = .object(members)
            }
            return calendar.answer(request, chosen: chosen) ?? []
        case "calendar.accept_proposal", "calendar.decline_proposal":
            // The card's proposal is no longer current once it is answered.
            for (message, invitation) in invitations {
                guard case .object(var members) = invitation, members["event"]?["id"]?.string == params["id"]
                else { continue }
                members["proposal"] = nil
                invitations[message] = .object(members)
            }
            return calendar.answer(request, chosen: chosen) ?? []
        case "mail.new_notices":
            let account = params["account"] ?? ""
            defer { newNotices[account] = nil }
            return result(["notices": .array(newNotices[account] ?? [])])
        case "mail.pending_discard":
            if let discardFailure { return [ScriptedEngine.error(discardFailure)] }
            return result(["id": .string(params["id"] ?? "")])
        case "mail.pending_release":
            return result(["released": .number(1)])
        case "mail.pending":
            let account = params["account"]
            return result(["pending": .array(pending.filter { account == nil || $0["account"]?.string == account })])
        case "mail.favorite":
            guard let index = folders.firstIndex(where: { $0.id == params["folder"] }) else {
                return [ScriptedEngine.error("not_found")]
            }
            folders[index].favorite = params["on"] == "yes"
            return result(folderJSON(folders[index]).objectMembers)
        case "mail.folder_sync":
            return folderSync(params)
        case "mail.folder_create", "mail.folder_rename", "mail.folder_move", "mail.folder_delete":
            return folderChange(request.command, params, chosen: chosen)
        case "mail.folder_changes":
            let account = params["account"]
            return result([
                "waiting": .array(foldersWaiting.filter { account == nil || $0 == account }.sorted().map(JSONValue.string)),
                "refused": .array(refusals.filter { account == nil || $0["account"]?.string == account })
            ])
        case "mail.folder_refusal_dismiss":
            guard let index = refusals.firstIndex(where: { $0["id"]?.string == params["id"] }) else {
                return [ScriptedEngine.error("not_found")]
            }
            refusals.remove(at: index)
            return result(["id": .string(params["id"] ?? "")])
        default:
            return [ScriptedEngine.result(.object([:]))]
        }
    }

    /// A folder made, renamed, moved or deleted, one change at a time per account as the engine
    /// takes them; a delete asks the owner first (`owner_choice`, the server's count in its report).
    private func folderChange(_ command: String, _ params: [String: String], chosen: Bool) -> [JSONValue] {
        let index = folders.firstIndex { $0.id == params["id"] }
        let account = command == "mail.folder_create" ? params["account"] ?? "" : index.map { folders[$0].account } ?? ""
        if command != "mail.folder_create", index == nil { return [ScriptedEngine.error("not_found")] }
        if foldersWaiting.contains(account) { return [ScriptedEngine.error("folder_change_waiting")] }
        var changed: MailFolder?
        switch command {
        case "mail.folder_create":
            let id = addFolder(account, params["name"] ?? "", parent: params["parent"])
            changed = folders.first { $0.id == id }
        case "mail.folder_rename":
            guard let index else { break }
            folders[index].name = params["name"] ?? ""
            folders[index].path = folders[index].name
            changed = folders[index]
        case "mail.folder_move":
            guard let index else { break }
            folders[index].parent = params["parent"]
            changed = folders[index]
        default:
            guard let index else { break }
            let id = folders[index].id
            guard chosen else {
                var report: [String: JSONValue] = [
                    "folder": .string(folders[index].name), "path": .string(folders[index].path), "account": .string(account)
                ]
                if let count = serverCounts[id] { report["messages"] = .number(Double(count)) }
                return [ScriptedEngine.error("owner_choice", "Delete the folder?", payload: .object(report))]
            }
            chosenDeletes.append(id)
            var gone: Set<String> = [id]
            for _ in folders.indices {
                for folder in folders where folder.parent.map(gone.contains) ?? false { gone.insert(folder.id) }
            }
            folders.removeAll { gone.contains($0.id) }
            messages.removeAll { gone.contains($0.folder) }
        }
        if folderChangesWait { foldersWaiting.insert(account) }
        if let changed { return result(folderJSON(changed).objectMembers) }
        return result(["id": .string(params["id"] ?? "")])
    }

    /// A piece of a download, as protocol.md bounds it.
    static let piece = 512 << 10

    private static func unsubscribeJSON(_ leave: Unsubscribe) -> JSONValue {
        var out: [String: JSONValue] = ["kind": .string(leave.kind), "list": .string(leave.list), "key": .string(leave.key)]
        if let link = leave.link { out["link"] = .string(link) }
        if leave.done { out["done"] = .bool(true) }
        return .object(out)
    }

    private func read(_ message: Message) -> JSONValue {
        let body = bodies[message.id] ?? Body()
        var members = row(message).objectMembers
        members["subject"] = .string(body.subject ?? message.subject)
        members["text"] = .string(body.text)
        members["cc"] = .array([])
        if !body.bcc.isEmpty { members["bcc"] = .array(body.bcc.map { .object(["email": .string($0)]) }) }
        if let html = body.html { members["html"] = .string(html) }
        members["attachments"] = .array(body.parts.enumerated().map { index, part in
            var info: [String: JSONValue] = [
                "index": .number(Double(index)), "name": .string(part.name), "type": .string(part.type),
                "size": .number(Double(part.data.count))
            ]
            if let cid = part.contentID { info["content_id"] = .string(cid) }
            if part.calendar { info["calendar"] = .bool(true) }
            return .object(info)
        })
        for (key, value) in body.protection { members[key] = value }
        if body.fromParts { members["from_parts"] = .bool(true) }
        if body.phishing { members["phishing"] = .bool(true) }
        if let leave = body.unsubscribe { members["unsubscribe"] = Self.unsubscribeJSON(leave) }
        if body.picturesAllowed ?? (picturesMayBeAllowed(message, body) && onList(message)) {
            members["pictures_allowed"] = .bool(true)
        }
        if picturesMayBeAllowed(message, body), message.from.contains("@") {
            let from = message.from.lowercased()
            let domain = from.split(separator: "@").last.map(String.init) ?? ""
            members["pictures_address"] = .string(from)
            if let shown = Self.shown[from] { members["pictures_address_shown"] = .string(shown) }
            if !Self.sharedDomains.contains(domain) {
                members["pictures_domain"] = .string(domain)
                if let shown = Self.shown[domain] { members["pictures_domain_shown"] = .string(shown) }
            }
        }
        return .object(members)
    }

    /// An attached message as `mail.attached` answers it: in no thread or folder, from Bo.
    private func attached(_ id: String, _ body: Body) -> JSONValue {
        var members = read(Message(
            id: id, thread: "", account: "", folder: "", date: Date(timeIntervalSince1970: 1_800_000_000),
            from: "bo@example.org", to: "anna@example.org", subject: body.subject ?? "", unread: false, flagged: false,
            focus: .focused)).objectMembers
        for key in ["pictures_allowed", "pictures_address", "pictures_domain"] { members.removeValue(forKey: key) }
        return .object(members)
    }

    /// The domains the engine refuses to keep, as far as the tests use them.
    static let sharedDomains: Set<String> = ["gmail.com", "hotmail.co.uk"]
    /// What the engine shows of keys in IDNA's ASCII form, as far as the tests use them.
    static let shown: [String: String] = [
        "xn--exmple-cua.se": "exämple.se", "åsa@xn--exmple-cua.se": "åsa@exämple.se"
    ]

    /// As the engine has it: the message is in no Junk, Trash, Sent or Drafts, and its content may
    /// fetch pictures.
    private func picturesMayBeAllowed(_ message: Message, _ body: Body) -> Bool {
        let kind = folders.first { $0.id == message.folder }?.kind
        return ![MailFolderKind.junk, .trash, .sent, .drafts].contains(kind) && !body.phishing
            && body.protection["allows_remote_content"] != .bool(false)
    }

    /// The sender's address or domain is on the list.
    private func onList(_ message: Message) -> Bool {
        let from = message.from.lowercased()
        let domain = from.split(separator: "@").last.map(String.init) ?? ""
        return pictureSenders.contains(from) || pictureSenders.contains(domain)
    }

    private func result(_ members: [String: JSONValue], next: String? = nil) -> [JSONValue] {
        [ScriptedEngine.result(.object(members), next: next)]
    }

    private func inList(_ message: Message, folder: String?) -> Bool {
        if let folder { return message.folder == folder }
        return folders.first { $0.id == message.folder }?.kind == .inbox
    }

    private func list(_ given: [String: String], cursor: String?) -> [JSONValue] {
        // A cursor is the list's params and the last row of the page before, by date and id, as the
        // engine's: the next page is the rows after that row as the list is now.
        var params = given
        var after: (date: Double, id: String)?
        if let cursor, let data = Data(base64Encoded: cursor),
            let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            params = saved
            if let date = saved["after_date"].flatMap(Double.init), let id = saved["after_id"] { after = (date, id) }
        }
        let folder = params["folder"]
        let threads = params["threads"].map { Set($0.split(separator: ",").map(String.init)) }
        let kept = messages.filter { message in
            guard inList(message, folder: folder) else { return false }
            switch params["filter"] {
            case "unread": guard message.unread else { return false }
            case "flagged": guard message.flagged else { return false }
            case "attachments": guard message.attachments else { return false }
            default: break
            }
            switch params["focus"] {
            case "focused": return message.focus == .focused
            case "other": return message.focus == .other
            default: return true
            }
        }
        var newest: [String: Message] = [:]
        var counts: [String: Int] = [:]
        for message in messages where inList(message, folder: folder) {
            counts[message.thread, default: 0] += 1
        }
        for message in kept where newest[message.thread].map({ message.date > $0.date }) ?? true {
            newest[message.thread] = message
        }
        var rows = newest.values.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id > $1.id }
        if let threads {
            rows = rows.filter { threads.contains($0.thread) }
            return result(["messages": .array(rows.map { row($0, count: counts[$0.thread] ?? 1) })])
        }
        if let after {
            rows = rows.filter { row in
                let date = row.date.timeIntervalSince1970
                return date != after.date ? date < after.date : row.id < after.id
            }
        }
        let limit = Int(params["limit"] ?? "") ?? 50
        let page = Array(rows.prefix(limit))
        var next: String?
        if let last = page.last, page.count < rows.count {
            params["after_date"] = String(last.date.timeIntervalSince1970)
            params["after_id"] = last.id
            next = (try? JSONEncoder().encode(params))?.base64EncodedString()
        }
        return result(["messages": .array(page.map { row($0, count: counts[$0.thread] ?? 1) })], next: next)
    }

    /// The held mail a search finds: every word in the subject or the sender, the keys a test uses,
    /// and the structured params as the engine takes them.
    private func searched(_ params: [String: String]) -> [Message] {
        let terms = (params["query"] ?? "").split(separator: " ").map { $0.replacingOccurrences(of: "\"", with: "").lowercased() }
        let words = (params["text"] ?? "").split(separator: " ").map { $0.lowercased() }
        let people = Set((params["people"] ?? "").split(separator: ",").map { $0.lowercased() })
        return messages.filter { message in
            if !people.isEmpty {
                let from = people.contains(message.from.lowercased())
                let to = message.to.lowercased().split(separator: ",").contains {
                    people.contains($0.trimmingCharacters(in: .whitespaces))
                }
                switch params["direction"] {
                case "from": guard from else { return false }
                case "to": guard to else { return false }
                default: guard from || to else { return false }
                }
            }
            for (name, value) in [("unread", message.unread), ("flagged", message.flagged), ("attachment", message.attachments)] {
                if let wanted = params[name], (wanted == "yes") != value { return false }
            }
            if !words.allSatisfy({ message.subject.lowercased().contains($0) || message.from.lowercased().contains($0) }) {
                return false
            }
            return terms.allSatisfy { term in
                if term == "is:unread" { return message.unread }
                if term == "is:flagged" { return message.flagged }
                if term == "has:attachment" { return message.attachments }
                if term.hasPrefix("before:") { return true }
                // As the engine does: a whole address is that address, a part matches as text.
                if let address = term.split(separator: ":", maxSplits: 1).last, term.hasPrefix("from:") {
                    return Self.matches(message.from.lowercased(), String(address))
                }
                if let address = term.split(separator: ":", maxSplits: 1).last, term.hasPrefix("to:") {
                    return Self.matches(message.to.lowercased(), String(address))
                }
                return message.subject.lowercased().contains(term) || message.from.lowercased().contains(term)
            }
        }.sorted { $0.date > $1.date }
    }

    private static func matches(_ address: String, _ value: String) -> Bool {
        value.contains("@") && value.contains(".") ? address == value : address.contains(value)
    }

    private func search(_ params: [String: String], cursor: String?) -> [JSONValue] {
        if endlessSearch, endlessPagesServed < 1000 {
            endlessPagesServed += 1
            return result(["messages": .array([])], next: "more")
        }
        var answer: [String: JSONValue] = [:]
        if params["server"] == "yes" {
            let found = searchedOnServers(params).map(\.id)
            messages += onServers.filter { found.contains($0.id) }
            onServers.removeAll { found.contains($0.id) }
            broughtIn.formUnion(found)
            if !found.isEmpty { answer["brought_in"] = .array(found.map(JSONValue.string)) }
            if !searchTimedOut.isEmpty { answer["timed_out"] = .array(searchTimedOut.map(JSONValue.string)) }
            if !searchFailed.isEmpty { answer["failed"] = .array(searchFailed.map(JSONValue.string)) }
        }
        answer["messages"] = .array(searched(params).map { row($0) })
        return result(answer)
    }

    private func searchedOnServers(_ params: [String: String]) -> [Message] {
        let held = messages
        messages = onServers
        defer { messages = held }
        return searched(params)
    }

    private func change(_ command: String, _ params: [String: String]) -> [JSONValue] {
        let ids = (params["ids"] ?? "").split(separator: ",").map(String.init)
        var outcomes: [JSONValue] = []
        for id in ids {
            guard let index = messages.firstIndex(where: { $0.id == id }) else {
                outcomes.append(.object(["id": .string(id), "outcome": .string("failed"), "code": .string("not_found")]))
                continue
            }
            if let code = failingMessages[id] {
                outcomes.append(.object(["id": .string(id), "outcome": .string("failed"), "code": .string(code)]))
                continue
            }
            let account = messages[index].account
            switch command {
            case "mail.mark":
                if let read = params["read"] { messages[index].unread = read != "yes" }
                if let flagged = params["flagged"] { messages[index].flagged = flagged == "yes" }
            case "mail.move": messages[index].folder = params["folder"] ?? messages[index].folder
            case "mail.archive": messages[index].folder = folder(account, .archive)
            case "mail.block":
                let address = messages[index].from.lowercased()
                if !blocked.contains(where: { $0.account == account && $0.address == address }) {
                    blocked.append(Blocked(account: account, address: address, blockedAt: Date()))
                }
                messages[index].folder = folder(account, .junk)
            case "mail.report":
                // Not junk takes mail out of Junk to the Inbox and leaves it anywhere else.
                let junk = folder(account, .junk)
                if params["notJunk"] != "yes" {
                    messages[index].folder = junk
                } else if messages[index].folder == junk {
                    messages[index].folder = folder(account, .inbox)
                }
            default:
                if messages[index].folder == folder(account, .trash) {
                    messages.remove(at: index)
                } else {
                    messages[index].folder = folder(account, .trash)
                }
            }
            outcomes.append(.object(["id": .string(id), "outcome": .string("ok")]))
        }
        return result(["results": .array(outcomes)])
    }

    private func folderJSON(_ folder: MailFolder) -> JSONValue {
        var members: [String: JSONValue] = [
            "id": .string(folder.id), "account": .string(folder.account), "name": .string(folder.name),
            "path": .string(folder.path), "kind": .string(folder.kind.rawValue),
            "unread": .number(Double(messages.filter { $0.folder == folder.id && $0.unread }.count)),
            "favorite": .bool(folder.favorite)
        ]
        if let parent = folder.parent { members["parent"] = .string(parent) }
        members["sync"] = .string((folder.sync ?? Self.defaultSync(folder.kind)).rawValue)
        members["alerts"] = .bool(folder.alerts || folder.kind == .inbox)
        return .object(members)
    }

    /// A folder's sync when the owner chose none, as the engine has it: kept for the Inbox, Sent and
    /// Archive, synced when opened for the rest.
    static func defaultSync(_ kind: MailFolderKind) -> MailFolderSync {
        [.inbox, .sent, .archive].contains(kind) ? .kept : .onOpen
    }

    /// `mail.folder_sync` as the engine answers it: the Inbox always kept and alerting, at most ten
    /// alerting folders besides it.
    private func folderSync(_ params: [String: String]) -> [JSONValue] {
        guard let index = folders.firstIndex(where: { $0.id == params["folder"] }) else {
            return [ScriptedEngine.error("not_found")]
        }
        let mode = params["mode"].flatMap(MailFolderSync.init(rawValue:))
        let alerts = params["alerts"].map { $0 == "yes" }
        if folders[index].kind == .inbox, mode.map({ $0 != .kept }) == true || alerts == false {
            return [ScriptedEngine.error("special_folder")]
        }
        if alerts == true, !folders[index].alerts,
           folders.filter({ $0.account == folders[index].account && $0.alerts && $0.kind != .inbox }).count >= 10 {
            return [ScriptedEngine.error("too_many_alerts")]
        }
        if let mode { folders[index].sync = mode }
        if let alerts { folders[index].alerts = alerts }
        return result(folderJSON(folders[index]).objectMembers)
    }

    /// `mail.thread` as the engine answers it: with `opened`, the messages in Deleted and Junk only
    /// when the opened one is there, it itself always.
    private func thread(_ params: [String: String]) -> [JSONValue] {
        var rows = messages.filter { $0.thread == params["thread"] && (params["folder"] == nil || $0.folder == params["folder"]) }
            .sorted { $0.date < $1.date }
        guard !rows.isEmpty else { return [ScriptedEngine.error("not_found")] }
        let kind = { (message: Message) in self.folders.first { $0.id == message.folder }?.kind }
        let apart = { (message: Message) in [MailFolderKind.trash, .junk].contains(kind(message)) }
        if let id = params["opened"], let opened = messages.first(where: { $0.id == id }), !apart(opened) {
            rows = rows.filter { $0.id == id || !apart($0) }
        }
        return result(["messages": .array(rows.map { row($0) })])
    }

    private func row(_ message: Message, count: Int = 1) -> JSONValue {
        .object([
            "id": .string(message.id), "thread": .string(message.thread), "account": .string(message.account),
            "folder": .string(message.folder), "date": .string(message.date.formatted(.iso8601)),
            "from": .object(["name": .string("Bo"), "email": .string(message.from)]),
            "to": .array(message.to.split(separator: ",").map {
                .object(["email": .string($0.trimmingCharacters(in: .whitespaces))])
            }),
            "subject": .string(message.subject), "preview": .string(""), "unread": .bool(message.unread),
            "flagged": .bool(message.flagged), "has_attachments": .bool(message.attachments),
            "focus": .string(message.focus.rawValue), "thread_count": .number(Double(count)),
            "invitation": .bool(message.invitation), "protected": .bool(message.protected)
        ])
    }
}

extension JSONValue {
    var objectMembers: [String: JSONValue] {
        if case .object(let members) = self { return members }
        return [:]
    }
}

/// The app over a fake engine of mail, started: the screens' tests drive the lists through it.
@MainActor
struct MailWorld {
    let mail: FakeMailEngine
    let engine: ScriptedEngine
    let app: AppModel

    static func make(
        phone: PhoneExport? = nil, _ build: (FakeMailEngine) async -> Void = { _ in }
    ) async throws -> MailWorld {
        try await make(phone: phone, prepare: { _ in }, build)
    }

    /// `prepare` sets the app up before its engine starts (its modules, push, permission); with
    /// `starts` false the engine is left unstarted, as at launch before it answers.
    static func make(
        phone: PhoneExport? = nil, starts: Bool = true, prepare: (AppModel) -> Void,
        _ build: (FakeMailEngine) async -> Void = { _ in }
    ) async throws -> MailWorld {
        let mail = FakeMailEngine()
        await build(mail)
        let engine = ScriptedEngine(mail.script)
        await mail.answering(through: engine)
        await engine.setSettingsScript { request in await mail.settingsAnswer(request) }
        // An undo window that ends only when a test commits it, never because a busy Mac ran slow.
        let app = AppModel(
            client: AppModel.engineClient(engine), host: FakeEngineHost(engine: engine),
            pendingMail: PendingMail(sleep: { _ in
                await untilCancelled()
                throw CancellationError()
            }))
        app.phoneExport = phone
        app.push.notifyPermission = { true }
        app.setBadge = { _ in }
        prepare(app)
        if starts {
            await app.startEngine()
            // Its first look at what needs attention is part of the start.
            await app.settleAttention()
        }
        return MailWorld(mail: mail, engine: engine, app: app)
    }

    /// The commands run so far.
    func commands(_ name: String) async -> [CommandRequest] {
        await engine.commands.filter { $0.command == name }
    }

    /// Waits until `done` holds; throws `WaitRanOut` when the wait runs out.
    func until(
        _ what: String = "", fileID: String = #fileID, line: Int = #line, _ done: () async -> Bool
    ) async throws {
        try await waitUntilAsync(what, fileID: fileID, line: line, done)
    }

    /// A `contacts` broadcast for the account, as the engine sends one.
    func broadcastContacts(_ account: String, changed: [String] = [], added: [String] = [], removed: [String] = []) async {
        await engine.broadcast("contacts", .object([
            "account": .string(account), "added": .array(added.map(JSONValue.string)),
            "changed": .array(changed.map(JSONValue.string)), "removed": .array(removed.map(JSONValue.string))
        ]))
    }

    /// A `folders` broadcast for the account, as the engine sends one.
    func broadcastFolders(_ account: String) async {
        await engine.broadcast(
            "folders", .object(["account": .string(account), "added": .array([]), "changed": .array([]), "removed": .array([])]))
    }

    /// A `mail` broadcast, as the engine sends one, once the app has taken it.
    func broadcast(_ change: MailBroadcast) async {
        var payload: [String: JSONValue] = [
            "account": .string(change.account), "folder": .string(change.folder),
            "added": .array(change.added.map(JSONValue.string)), "changed": .array(change.changed.map(JSONValue.string)),
            "removed": .array(change.removed.map(JSONValue.string)), "threads": .array(change.threads.map(JSONValue.string))
        ]
        if let unread = change.unread { payload["unread"] = .number(Double(unread)) }
        await engine.broadcast("mail", .object(payload))
    }
}

