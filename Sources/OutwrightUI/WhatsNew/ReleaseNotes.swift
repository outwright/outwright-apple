// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// A released version, `X.Y.Z`: the leading three numbers of `0.2.3`, `0.2.3-4-gabc` (a local
/// build) or `0.2.3 (2026-11-21)` (a heading of the notes).
public struct NotesVersion: Comparable, Hashable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    /// The most digits a part may have.
    private static let maxDigits = 6

    public init?(_ text: some StringProtocol) {
        var parts: [Int] = []
        var rest = Substring(text)
        for index in 0..<3 {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard !digits.isEmpty, digits.count <= Self.maxDigits, let value = Int(digits) else { return nil }
            parts.append(value)
            rest = rest.dropFirst(digits.count)
            if index < 2 {
                guard rest.first == "." else { return nil }
                rest = rest.dropFirst()
            }
        }
        // `0.2.3.4` or `0.2.3x` is not a version; a suffix starts with `-`, `+` or a space.
        if let next = rest.first, !"-+ ".contains(next) { return nil }
        guard parts.count == 3 else { return nil }
        major = parts[0]
        minor = parts[1]
        patch = parts[2]
    }

    public static func < (lhs: NotesVersion, rhs: NotesVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    /// A local build's version (`0.2.4-ba1bd03`, from `make phone` or `make mac`): more than its
    /// X.Y.Z, which a release's version is exactly.
    static func isLocalBuild(_ build: String) -> Bool {
        NotesVersion(build).map { $0.description != build } ?? false
    }
}

/// The release notes file of a platform, as its app carries it.
public enum NotesFile: String, Sendable {
    case ios = "RELEASE_NOTES_IOS"
    case mac = "RELEASE_NOTES_MAC"
}

/// One version as a platform shows it: everything written under its heading.
public struct VersionNotes: Equatable, Sendable {
    public let version: NotesVersion
    /// What the window calls it: the version, or a local build's own version for what is unreleased.
    public let name: String
    /// Everything written under the version's heading, in order.
    public let blocks: [HelpBlock]

    init(version: NotesVersion, name: String? = nil, blocks: [HelpBlock]) {
        self.version = version
        self.name = name ?? version.description
        self.blocks = blocks
    }
}

/// Why the notes could not be read.
public enum ReleaseNotesError: Error, Equatable {
    /// More lines than the notes may have.
    case tooLong
    /// Markdown outside the help's subset, at this line of the file.
    case outsideSubset(line: Int)
    /// A `##` heading the notes do not have (a mistyped version), at this line.
    case unknownHeading(line: Int)
    /// The app carries no notes.
    case missing
}

/// A platform's release notes as the app shows them: per version (`## X.Y.Z (date)`) everything
/// written under its heading, which is also TestFlight's What to Test; `## Unreleased` is the next
/// release's.
public struct ReleaseNotes: Sendable {
    struct Version: Sendable {
        let version: NotesVersion
        var blocks: [HelpBlock] = []
    }

    /// The released versions in the file's order.
    var versions: [Version] = []
    /// `## Unreleased`, read so a mistake in it fails before a release, and shown only by a local
    /// build (`unreleased(build:)`).
    var unreleasedBlocks: [HelpBlock] = []

    /// The most lines the notes may have.
    static let maxLines = 20_000

    /// The versions newer than `after` and not newer than `through`, newest first (only `through`
    /// when `after` is unknown); a version with nothing written is left out.
    public func notes(after: NotesVersion?, through: NotesVersion) -> [VersionNotes] {
        let wanted = versions.filter { entry in
            guard let after else { return entry.version == through }
            return after < entry.version && entry.version <= through
        }
        return wanted.sorted { $0.version > $1.version }.compactMap { entry in
            Self.shown(entry.blocks, version: entry.version, name: nil)
        }
    }

    /// The newest version not newer than `through` with something written; nil with none.
    public func latest(through: NotesVersion) -> VersionNotes? {
        versions.filter { $0.version <= through && !$0.blocks.isEmpty }.max { $0.version < $1.version }
            .flatMap { Self.shown($0.blocks, version: $0.version, name: nil) }
    }

    /// `## Unreleased` as a local build shows it, under the build's own version (`build`, such as
    /// `0.2.4-ba1bd03`); nil when it says nothing or `build` has no X.Y.Z.
    public func unreleased(build: String) -> VersionNotes? {
        guard let version = NotesVersion(build) else { return nil }
        return Self.shown(unreleasedBlocks, version: version, name: build)
    }

    /// A version as shown; nil when nothing is written under it.
    private static func shown(_ blocks: [HelpBlock], version: NotesVersion, name: String?) -> VersionNotes? {
        blocks.isEmpty ? nil : VersionNotes(version: version, name: name, blocks: blocks)
    }

    /// Where a section's lines go.
    private enum Target {
        case none, version, unreleased
    }

    /// The notes read from the file's text.
    public static func read(_ text: String) throws(ReleaseNotesError) -> ReleaseNotes {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count <= maxLines else { throw ReleaseNotesError.tooLong }
        var notes = ReleaseNotes()
        var target = Target.none
        var body: [Substring] = []
        var bodyStart = 1
        for (index, line) in lines.enumerated() {
            if line.hasPrefix("## ") {
                notes.store(try blocks(body, firstLine: bodyStart), at: target)
                body = []
                guard let opened = notes.open(line.dropFirst(3)) else {
                    throw ReleaseNotesError.unknownHeading(line: index + 1)
                }
                target = opened
                bodyStart = index + 2
            } else if case .none = target {
                bodyStart = index + 2
            } else {
                body.append(line)
            }
        }
        notes.store(try blocks(body, firstLine: bodyStart), at: target)
        return notes
    }

    /// What a `## ` heading opens: `Unreleased`, or a released version (added here); nil for a
    /// heading the notes do not have.
    private mutating func open(_ heading: Substring) -> Target? {
        let name = heading.trimmingCharacters(in: .whitespaces)[...]
        if name == "Unreleased" { return .unreleased }
        // `0.2.3 (2026-11-21)`: the version, then its date in parentheses, as the release writes it.
        guard let version = NotesVersion(name) else { return nil }
        let date = name.dropFirst(version.description.count)
        guard date.isEmpty || (date.hasPrefix(" (") && date.hasSuffix(")")) else { return nil }
        versions.append(Version(version: version))
        return .version
    }

    /// A section's lines as blocks of the help's subset.
    private static func blocks(_ body: [Substring], firstLine: Int) throws(ReleaseNotesError) -> [HelpBlock] {
        switch Result(catching: { () throws(HelpError) in try HelpMarkdown.parse(body, firstLine: firstLine) }) {
        case .success(let found): return found
        case .failure(.outsideSubset(let line)): throw ReleaseNotesError.outsideSubset(line: line)
        case .failure: throw ReleaseNotesError.outsideSubset(line: firstLine)
        }
    }

    /// Keeps a section's blocks where they belong.
    private mutating func store(_ blocks: [HelpBlock], at target: Target) {
        switch target {
        case .none: break
        case .unreleased: unreleasedBlocks = blocks
        case .version:
            guard let last = versions.indices.last else { return }
            versions[last].blocks = blocks
        }
    }

    /// The notes the app carries: its platform's file among the app's resources (`App/app.yml`).
    public static func bundled(_ file: NotesFile, in bundle: Bundle = .main) throws(ReleaseNotesError) -> ReleaseNotes {
        try read(bundledText(file, in: bundle))
    }

    /// The text of the notes the app carries.
    static func bundledText(_ file: NotesFile, in bundle: Bundle) throws(ReleaseNotesError) -> String {
        guard let url = bundle.url(forResource: file.rawValue, withExtension: "md"),
            let text = try? String(contentsOf: url, encoding: .utf8)
        else { throw ReleaseNotesError.missing }
        return text
    }
}
