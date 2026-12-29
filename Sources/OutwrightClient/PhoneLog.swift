// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// One line of the phone's own log: when, where the failure was, and its cause as a code or an
/// error kind, never message content, an address, a token or a secret.
public struct PhoneLogEntry: Codable, Sendable, Equatable {
    public var time: String
    public var level: String
    public var msg: String
    public var place: String
    public var cause: String

    enum CodingKeys: String, CodingKey {
        case time, level, msg
        case place = "where"
        case cause
    }
}

/// The phone's log of failures outside the engine (`app.log` in the engine's home, the app group
/// the app and the notification extension share), written without the engine, so a failure to
/// open it is noted too. One JSON line per failure, as the engine's `daemon.log` is; turned over to
/// `app.log.1` before a line would take it past its limit. Every write and turnover holds an
/// advisory lock (`flock` on `app.log.lock`), so the app's and the extension's lines are not
/// mixed; a lock the other process keeps past a few tries drops the line rather than wait for it.
/// Writing never throws: a line that cannot be written is lost.
public struct PhoneLog: Sendable {
    public static let fileName = "app.log"
    public static let turnedOverName = "app.log.1"
    /// The file every writer locks while it turns the log over or appends to it.
    public static let lockName = "app.log.lock"
    /// The size the log is turned over at.
    public static let standardLimit = 1 << 20
    /// How often a held lock is tried before the line is dropped, and the pause between two tries
    /// in microseconds: at most some 40 ms on the main thread.
    static let lockTries = 20
    static let lockPause: useconds_t = 2_000
    /// Writers in this process take turns on it, each for at most its tries.
    private static let writing = NSLock()
    /// The most characters of a place or a cause a line keeps.
    static let fieldLimit = 256

    let home: URL
    let limit: Int
    let now: @Sendable () -> Date
    /// The pause between two tries for a held lock; nil is a short real one.
    let pause: (@Sendable () -> Void)?

    public init(
        home: URL, limit: Int = PhoneLog.standardLimit, now: @escaping @Sendable () -> Date = Date.init,
        pause: (@Sendable () -> Void)? = nil
    ) {
        self.home = home
        self.limit = limit
        self.now = now
        self.pause = pause
    }

    /// The log in the engine's home on this phone (`EngineHost.home`); nil without one.
    public static func at(appGroup: String?) -> PhoneLog? {
        guard let home = try? EngineHost.home(appGroup: appGroup) else { return nil }
        return PhoneLog(home: home)
    }

    /// Notes that something failed at `place`, for `cause`.
    public func note(_ place: String, _ cause: String) {
        let entry = PhoneLogEntry(
            time: Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(now()),
            level: "WARN", msg: "app", place: Self.field(place), cause: Self.field(cause))
        guard var line = try? JSONEncoder().encode(entry) else { return }
        line.append(UInt8(ascii: "\n"))
        locked { append(line) }
    }

    /// An error as a log line's cause: its code or kind, never its words for a person, which may
    /// carry what the failure was about.
    public static func cause(_ error: any Error) -> String {
        switch error {
        case let client as ClientError:
            clientCause(client)
        case let host as EngineHostError:
            hostCause(host)
        case let binding as BindingError:
            binding.words
        case let decoding as DecodingError:
            "decoding " + decodingKind(decoding)
        default:
            "\((error as NSError).domain) \((error as NSError).code)"
        }
    }

    private static func clientCause(_ error: ClientError) -> String {
        switch error {
        case .engine(let code, _, _): code
        case .closed: "closed"
        case .malformed: "malformed"
        case .protocolTooNew: "protocolTooNew"
        }
    }

    private static func hostCause(_ error: EngineHostError) -> String {
        switch error {
        case .noHome: "noHome"
        case .running: "running"
        // The engine's words carry no secret (`BindingError`).
        case .start(let words): "start: \(words)"
        case .engine(let words): "engine: \(words)"
        }
    }

    private static func decodingKind(_ error: DecodingError) -> String {
        switch error {
        case .typeMismatch: "typeMismatch"
        case .valueNotFound: "valueNotFound"
        case .keyNotFound: "keyNotFound"
        case .dataCorrupted: "dataCorrupted"
        @unknown default: "unknown"
        }
    }

    /// A place or a cause as a line keeps it: on one line, at most `fieldLimit` characters.
    private static func field(_ text: String) -> String {
        let flat = text.map { $0.isNewline || $0 == "\0" ? " " : String($0) }.joined()
        return String(flat.prefix(fieldLimit))
    }

    /// Runs `body` holding the log's lock, which a writer in another process (the extension or the
    /// app) takes too. The lock is tried a few times, a short pause apart, and never waited for:
    /// notes are made on the main thread, and a process suspended holding it would hang this one.
    /// Nothing runs when the lock can't be had. Writers in this process take turns first, so the
    /// tries only ever meet the other process.
    private func locked(_ body: () -> Void) {
        Self.writing.withLock { lockedAcrossProcesses(body) }
    }

    private func lockedAcrossProcesses(_ body: () -> Void) {
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let path = home.appending(path: Self.lockName).path(percentEncoded: false)
        let lock = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return }
        // Closing the file lets the lock go.
        defer { close(lock) }
        for attempt in 1...Self.lockTries {
            if flock(lock, LOCK_EX | LOCK_NB) == 0 {
                body()
                return
            }
            guard errno == EWOULDBLOCK || errno == EINTR, attempt < Self.lockTries else { return }
            if let pause { pause() } else { usleep(Self.lockPause) }
        }
    }

    /// Appends `line` to the log, turning it over first when it would pass the limit; under the lock.
    private func append(_ line: Data) {
        let files = FileManager.default
        let file = home.appending(path: Self.fileName)
        let size = (try? files.attributesOfItem(atPath: file.path(percentEncoded: false))[.size] as? Int) ?? 0
        if size > 0, size > limit - line.count {
            let older = home.appending(path: Self.turnedOverName)
            try? files.removeItem(at: older)
            try? files.moveItem(at: file, to: older)
        }
        if !files.fileExists(atPath: file.path(percentEncoded: false)) {
            guard files.createFile(atPath: file.path(percentEncoded: false), contents: nil,
                attributes: [.posixPermissions: 0o600]) else { return }
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        guard (try? handle.seekToEnd()) != nil else { return }
        try? handle.write(contentsOf: line)
    }
}
