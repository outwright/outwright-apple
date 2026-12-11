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

    /// The latest release of the repository (owner/name) against the running version.
    public static func check(
        current: String, repository: String, fetch: MacReleaseFetch
    ) async -> MacUpdateCheck {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest"),
            let data = try? await fetch(url), let release = parse(data)
        else { return .failed }
        guard let running = MacVersion(builtFrom: current) else { return .available(release) }
        return running < release.version ? .available(release) : .upToDate
    }

    /// GitHub's API over https, with no cookies or cache, answered within 15 seconds.
    public static let liveFetch: MacReleaseFetch = { url throws(MacReleaseError) in
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw .unreachable }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw .refused(status: status) }
        return data
    }
}

/// How GitHub is asked: a URL to the bytes it answers.
public typealias MacReleaseFetch = @Sendable (URL) async throws(MacReleaseError) -> Data

/// What a check for updates found.
public enum MacUpdateCheck: Equatable, Sendable {
    case upToDate
    case available(MacRelease)
    case failed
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
