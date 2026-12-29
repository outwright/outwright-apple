// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// A release's version: a plain X.Y.Z. A build of one's own carries a suffix (`0.3.0-abc1234`)
/// and is no release.
public struct MacVersion: Comparable, Sendable {
    let parts: [Int]

    public init?(_ text: String) {
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 3 else { return nil }
        var parts: [Int] = []
        for piece in pieces {
            guard (1...9).contains(piece.count), piece.allSatisfy({ $0.isASCII && $0.isNumber }),
                let number = Int(piece)
            else { return nil }
            parts.append(number)
        }
        self.parts = parts
    }

    /// The version major.minor.patch, each clamped to zero or more.
    public init(_ major: Int, _ minor: Int, _ patch: Int) {
        parts = [max(major, 0), max(minor, 0), max(patch, 0)]
    }

    /// The release a version is, or was built from: `0.3.0-abc1234` is built from 0.3.0.
    init?(builtFrom text: String) {
        let base = text.split(separator: "-", maxSplits: 1).first.map(String.init) ?? text
        self.init(base)
    }

    public static func isRelease(_ text: String) -> Bool { MacVersion(text) != nil }

    public static func < (lhs: MacVersion, rhs: MacVersion) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }

    public var text: String { parts.map(String.init).joined(separator: ".") }
}

/// Why the latest release could not be read.
public enum MacReleaseError: Error, Equatable, Sendable {
    case unreachable
    case refused(status: Int)
}

/// The latest release on GitHub: its version, its page, and its installer when it carries one for
/// that version.
public struct MacRelease: Equatable, Sendable {
    public let version: MacVersion
    public let page: URL
    public let installer: URL?

    /// The most of GitHub's answer read.
    static let maxAnswer = 1 << 20

    /// GitHub's `releases/latest` answer, read as hostile: a plain `vX.Y.Z` tag, https addresses,
    /// and the asset `Outwright-X.Y.Z.pkg` of that same version, on github.com.
    public static func parse(_ data: Data) -> MacRelease? {
        guard data.count <= maxAnswer, let answer = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
            return nil
        }
        let tag = answer.tag.hasPrefix("v") ? String(answer.tag.dropFirst()) : answer.tag
        guard let version = MacVersion(tag), let page = URL(string: answer.page), page.scheme == "https" else {
            return nil
        }
        let name = "Outwright-\(version.text).pkg"
        let installer = answer.assets?.first { $0.name == name }
            .flatMap { URL(string: $0.download) }
            .flatMap { url in
                url.scheme == "https" && url.host() == "github.com" && url.lastPathComponent == name ? url : nil
            }
        return MacRelease(version: version, page: page, installer: installer)
    }

    /// The site's answer (`GET /api/mac`), read as hostile: a plain version, its page on
    /// github.com over https, and the installer `Outwright-X.Y.Z.pkg` of that same version there.
    public static func parseSite(_ data: Data) -> MacRelease? {
        guard data.count <= maxAnswer, let answer = try? JSONDecoder().decode(SiteRelease.self, from: data),
            let version = MacVersion(answer.version), let page = URL(string: answer.page),
            page.scheme == "https", page.host() == "github.com"
        else { return nil }
        let name = "Outwright-\(version.text).pkg"
        let installer = answer.url.flatMap { URL(string: $0) }.flatMap { url in
            url.scheme == "https" && url.host() == "github.com" && url.lastPathComponent == name ? url : nil
        }
        return MacRelease(version: version, page: page, installer: installer)
    }

    /// The latest release against the running version: from the site when the build names it,
    /// reporting what the app runs on, else from the repository on GitHub, reporting nothing.
    public static func check(
        current: String, settings: MacUpdateSettings, report: MacCheckReport, fetch: MacReleaseFetch
    ) async -> MacUpdateCheck {
        if let endpoint = settings.endpoint {
            guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return .failed }
            parts.queryItems = report.queryItems
            guard let url = parts.url else { return .failed }
            return await read(url, fetch: fetch, parse: parseSite, current: current)
        }
        guard let repository = settings.repository else { return .failed }
        return await check(current: current, repository: repository, fetch: fetch)
    }

    /// The latest release of the repository (owner/name) against the running version.
    public static func check(
        current: String, repository: String, fetch: MacReleaseFetch
    ) async -> MacUpdateCheck {
        let address = "https://api.github.com/repos/\(repository)/releases/latest"
        guard let url = URL(string: address) else { return .failed }
        return await read(url, fetch: fetch, parse: parse, current: current)
    }

    /// The feed's answer against the running version: an unreachable feed is the owner's connection,
    /// a refusal or an answer that is no release is the feed's own fault.
    private static func read(
        _ url: URL, fetch: MacReleaseFetch, parse: (Data) -> MacRelease?, current: String
    ) async -> MacUpdateCheck {
        let data: Data
        do throws(MacReleaseError) { data = try await fetch(url) } catch {
            switch error {
            case .unreachable: return .failed
            case .refused(let status): return .feedFault(detail: "HTTP \(status)")
            }
        }
        guard let release = parse(data) else { return .feedFault(detail: "unparseable") }
        return compare(current, release)
    }

    private static func compare(_ current: String, _ release: MacRelease) -> MacUpdateCheck {
        guard let running = MacVersion(builtFrom: current) else { return .available(release) }
        return running < release.version ? .available(release) : .upToDate
    }

    /// The release's source (the site or GitHub's API) over https, with no cookies or cache,
    /// answered within 15 seconds.
    public static let liveFetch: MacReleaseFetch = { url throws(MacReleaseError) in
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw .unreachable }
        return try answer(data, response: response, requested: url)
    }

    /// What the feed's answer is: its data when it is the feed's own 2xx, a refusal that is ours
    /// (not found, gone, a server fault but 511) when the feed's own host says so, and otherwise the
    /// owner's connection: another host answering (a portal after a redirect), a proxy, a rate limit.
    static func answer(
        _ data: Data, response: URLResponse?, requested: URL
    ) throws(MacReleaseError) -> Data {
        guard let http = response as? HTTPURLResponse, let host = http.url?.host(), host == requested.host() else {
            throw .unreachable
        }
        let status = http.statusCode
        if (200..<300).contains(status) { return data }
        if status == 404 || status == 410 || ((500..<600).contains(status) && status != 511) {
            throw .refused(status: status)
        }
        throw .unreachable
    }
}

/// Who asked for the check: the owner, with Check for Updates, or the app by itself.
public enum MacCheckTrigger: String, Sendable {
    case clicked
    case automatic
}

/// What this Mac runs: the system's version and the processor.
public struct MacRunningSystem: Equatable, Sendable {
    public var osVersion: String
    public var arch: String

    public init(osVersion: String, arch: String) {
        self.osVersion = osVersion
        self.arch = arch
    }

    public static let unknown = MacRunningSystem(osVersion: "unknown", arch: "unknown")

    /// This Mac: the system's version, and Apple silicon (arm64) or Intel (x86_64), Apple silicon
    /// also when the app runs translated.
    public static var live: MacRunningSystem {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        var arm: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let found = sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0) == 0
        return MacRunningSystem(
            osVersion: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
            arch: found && arm == 1 ? "arm64" : "x86_64")
    }
}

/// What a check tells the site about the app: its version, the platform and its version, the
/// processor, the install's random id and who asked.
public struct MacCheckReport: Equatable, Sendable {
    public var appVersion: String
    public var system: MacRunningSystem
    public var device: String
    public var trigger: MacCheckTrigger

    public init(appVersion: String, system: MacRunningSystem, device: String, trigger: MacCheckTrigger) {
        self.appVersion = appVersion
        self.system = system
        self.device = device
        self.trigger = trigger
    }

    var queryItems: [URLQueryItem] {
        [
            URLQueryItem(name: "version", value: appVersion), URLQueryItem(name: "platform", value: "macos"),
            URLQueryItem(name: "os_version", value: system.osVersion), URLQueryItem(name: "arch", value: system.arch),
            URLQueryItem(name: "device", value: device), URLQueryItem(name: "trigger", value: trigger.rawValue)
        ]
    }
}

/// How the release's source is asked: a URL to the bytes it answers.
public typealias MacReleaseFetch = @Sendable (URL) async throws(MacReleaseError) -> Data

/// What a check for updates found.
public enum MacUpdateCheck: Equatable, Sendable {
    case upToDate
    case available(MacRelease)
    /// The feed could not be reached: the owner's connection.
    case failed
    /// The feed answered, with an error status or something that is not a release: our fault, not
    /// the owner's; `detail` is the status or "unparseable".
    case feedFault(detail: String)
}

/// The site's answer, the fields read; no `url` when the release carries no installer.
private struct SiteRelease: Decodable {
    let version: String
    let url: String?
    let page: String
}

/// GitHub's `releases/latest` answer, the fields read.
private struct GitHubRelease: Decodable {
    let tag: String
    let page: String
    let assets: [GitHubAsset]?

    enum CodingKeys: String, CodingKey {
        case tag = "tag_name"
        case page = "html_url"
        case assets
    }
}

private struct GitHubAsset: Decodable {
    let name: String
    let download: String

    enum CodingKeys: String, CodingKey {
        case name
        case download = "browser_download_url"
    }
}
