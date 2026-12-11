// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
internal import Security

/// The small agreements between the engine and the phone's platform services, kept apart from the
/// services themselves (which need the system) so they are tested.
public enum PlatformCodes {
    /// The error text a keychain read answers while the phone is locked (engine/mobile/app Locked):
    /// the engine then sees the value as locked, never as missing.
    public static let locked = "locked"

    /// The error text a keychain add answers when a value is kept under the key already
    /// (engine/mobile/app Exists): the app and its extension making one secret at once keep one.
    public static let exists = "exists"

    /// The error text opening the engine answers while another engine holds its home (engine/mobile/app
    /// Running): the app's, for the notification extension.
    public static let running = "running"

    /// What a keychain read found.
    public enum SecretsRead: Equatable, Sendable {
        case found(Data)
        case missing
        /// The keychain cannot be read until the phone is unlocked for the first time.
        case locked
        /// The keychain refused with this status.
        case failed(Int32)
    }

    /// A read's outcome from what the keychain answered (`SecItemCopyMatching`'s status and data).
    public static func secretsRead(status: Int32, data: Data?) -> SecretsRead {
        switch status {
        case errSecSuccess:
            guard let data, !data.isEmpty else { return .missing }
            return .found(data)
        case errSecItemNotFound: return .missing
        case errSecInteractionNotAllowed: return .locked
        default: return .failed(status)
        }
    }

    /// What App Attest's key lookup does with what the keychain held.
    public enum AttestKeyStep: Equatable, Sendable {
        /// The key kept under this id.
        case use(String)
        /// No key is kept: a new one is made and kept.
        case make
        /// The keychain could not say (locked, failing, unreadable): no new key, which would lose
        /// the one the relay knows the device by.
        case refuse
    }

    /// The key lookup's step from the keychain's read.
    public static func attestKey(_ read: SecretsRead) -> AttestKeyStep {
        switch read {
        case .found(let data):
            guard let id = String(data: data, encoding: .utf8), !id.isEmpty else { return .refuse }
            return .use(id)
        case .missing: return .make
        case .locked, .failed: return .refuse
        }
    }

    /// How long until a reminder fires; nil when its time has come and gone, so it is not shown.
    public static func reminderDelay(fire: Date, now: Date) -> TimeInterval? {
        let delay = fire.timeIntervalSince(now)
        return delay > 0 ? delay : nil
    }

    /// A reminder's body in the phone's language and clock (12 or 24 hours), from the times and
    /// place the engine carries in its info: a timed occurrence's `start` and `end` (Unix seconds),
    /// with its day when it is not today's, or an all-day one's `day` (YYYY-MM-DD); then its place.
    /// Without them, the engine's own text.
    public static func reminderBody(
        info: [String: String], fallback: String, now: Date, locale: Locale, zone: TimeZone
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        calendar.locale = locale
        let when: String
        if let day = info["day"] {
            let parts = day.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
            else { return fallback }
            when = date.formatted(Self.dayStyle(locale: locale, zone: zone))
        } else if let startText = info["start"], let endText = info["end"], let startSeconds = Int64(startText),
            let endSeconds = Int64(endText) {
            let start = Date(timeIntervalSince1970: TimeInterval(startSeconds))
            let end = Date(timeIntervalSince1970: TimeInterval(endSeconds))
            let time = Date.FormatStyle(
                date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: zone)
            let times = start.formatted(time) + "–" + end.formatted(time)
            when = calendar.isDate(start, inSameDayAs: now)
                ? times : start.formatted(Self.dayStyle(locale: locale, zone: zone)) + " " + times
        } else {
            return fallback
        }
        guard let place = info["place"]?.trimmingCharacters(in: .whitespacesAndNewlines), !place.isEmpty else {
            return when
        }
        return when + " · " + place
    }

    /// A day as a reminder names it: its weekday, day and month, short.
    private static func dayStyle(locale: Locale, zone: TimeZone) -> Date.FormatStyle {
        var style = Date.FormatStyle(locale: locale, timeZone: zone).weekday(.abbreviated).day().month(.abbreviated)
        style.timeZone = zone
        return style
    }

    /// A notification's info as the engine sends it (a JSON object of strings), as the
    /// notification's user info; anything else is no info.
    public static func notificationInfo(_ json: String) -> [String: String] {
        guard json.utf8.count <= 4096, let data = json.data(using: .utf8),
            let value = try? JSONDecoder().decode(JSONValue.self, from: data), case let .object(members) = value
        else { return [:] }
        var info: [String: String] = [:]
        for (key, member) in members {
            if let text = member.string { info[key] = text }
        }
        return info
    }

    /// A neighbour's address as the engine dials it: the host as text ("192.0.2.7", "fe80::1%en0")
    /// and the port.
    public struct NeighbourAddress: Equatable, Sendable {
        public let host: String
        public let port: Int

        public init(host: String, port: Int) {
            self.host = host
            self.port = port
        }
    }

    /// The addresses a Bonjour service resolved to (`NetService.addresses`, each a `sockaddr_in` or
    /// `sockaddr_in6`) as the engine dials them, best first: IPv4, routable IPv6, link-local IPv6,
    /// link-local IPv4, then the peer-to-peer links (`awdl`, `llw`). A link-local IPv6 address
    /// carries its interface's name as its zone (`zone` names an interface index), else the index;
    /// anything else, or a malformed one, is left out.
    public static func neighbourAddresses(_ addresses: [Data], zone: (UInt32) -> String?) -> [NeighbourAddress] {
        var ranked: [(rank: Int, address: NeighbourAddress)] = []
        for data in addresses {
            guard let found = neighbourAddress([UInt8](data), zone: zone) else { continue }
            if !ranked.contains(where: { $0.address == found.address }) { ranked.append(found) }
        }
        let sorted = ranked.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
        return sorted.map(\.element.address)
    }

    private static let inet: UInt8 = 2
    private static let inet6: UInt8 = 30

    private static func neighbourAddress(
        _ bytes: [UInt8], zone: (UInt32) -> String?
    ) -> (rank: Int, address: NeighbourAddress)? {
        guard bytes.count >= 8 else { return nil }
        let port = Int(bytes[2]) << 8 | Int(bytes[3])
        guard port > 0 else { return nil }
        switch bytes[1] {
        case inet:
            let host = bytes[4..<8].map { String($0) }.joined(separator: ".")
            let linkLocal = bytes[4] == 169 && bytes[5] == 254
            guard bytes[4] != 0 else { return nil }
            return (linkLocal ? 3 : 0, NeighbourAddress(host: host, port: port))
        case inet6 where bytes.count >= 28:
            let address = Array(bytes[8..<24])
            let linkLocal = address[0] == 0xFE && address[1] & 0xC0 == 0x80
            var host = ipv6Text(address)
            guard host != "::" else { return nil }
            guard linkLocal else { return (1, NeighbourAddress(host: host, port: port)) }
            // The scope id in the host's order, little-endian on every Apple system.
            let index = UInt32(bytes[24]) | UInt32(bytes[25]) << 8 | UInt32(bytes[26]) << 16 | UInt32(bytes[27]) << 24
            guard index != 0 else { return nil }
            let name = zone(index) ?? String(index)
            host += "%" + name
            let peerToPeer = name.hasPrefix("awdl") || name.hasPrefix("llw")
            return (peerToPeer ? 4 : 2, NeighbourAddress(host: host, port: port))
        default:
            return nil
        }
    }

    /// Sixteen octets as IPv6 text in RFC 5952's form: lower-case hex, no leading zeros, the
    /// longest run of two or more zero groups (the first of equals) as "::".
    static func ipv6Text(_ octets: [UInt8]) -> String {
        guard octets.count == 16 else { return "" }
        let groups = stride(from: 0, to: 16, by: 2).map { Int(octets[$0]) << 8 | Int(octets[$0 + 1]) }
        var best = (start: -1, length: 0)
        var run = (start: -1, length: 0)
        for (index, group) in groups.enumerated() {
            if group == 0 {
                run = run.start < 0 ? (index, 1) : (run.start, run.length + 1)
                if run.length > best.length { best = run }
            } else {
                run = (-1, 0)
            }
        }
        let text = groups.map { String($0, radix: 16) }
        guard best.length >= 2 else { return text.joined(separator: ":") }
        let head = text[0..<best.start].joined(separator: ":")
        let tail = text[(best.start + best.length)...].joined(separator: ":")
        return head + "::" + tail
    }

    /// How long one Bonjour resolution of the other device of a setup move may take.
    public static let resolveTimeout: TimeInterval = 5

    /// The pause before a failed resolution is tried again, after `failures` failures in a row; nil
    /// when it is not tried again. The tries fill the scanning device's 30 seconds of looking, and
    /// stop there: a browse that still lists the device does not change, so nothing else retries.
    public static func resolveRetry(afterFailures failures: Int) -> TimeInterval? {
        (1...5).contains(failures) ? 1 : nil
    }

    /// The device's name as a setup carries it, from its model identifier (`hw.machine`, or the
    /// simulator's `SIMULATOR_MODEL_IDENTIFIER`): its family, "iPhone", "iPad" or "iPod", as iOS
    /// itself names the device to an app without the user-assigned-name entitlement. "" for any
    /// other, so the engine names it itself.
    public static func deviceName(model: String) -> String {
        for family in ["iPhone", "iPad", "iPod"] {
            guard model.hasPrefix(family) else { continue }
            let rest = model.dropFirst(family.count)
            if rest.first.map({ $0.isNumber }) ?? false { return family }
        }
        return ""
    }
}
