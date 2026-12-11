// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
/// Which of the Mail sidebar's sections are folded (Favorites, each account), kept across launches
/// as one stored string; every section is open until folded.
public struct MacSidebarSections: Equatable, Sendable {
    /// Favorites' section; an account's section is its id.
    public static let favorites = ":favorites"

    private var folded: Set<String>

    /// Read from `stored`, as `stored` writes it.
    public init(stored: String) {
        folded = Set(stored.split(separator: "\n").map(String.init))
    }

    /// What is kept: the folded sections, one per line.
    public var stored: String { folded.sorted().joined(separator: "\n") }

    public func isExpanded(_ section: String) -> Bool { !folded.contains(section) }

    public mutating func setExpanded(_ section: String, _ expanded: Bool) {
        if expanded { folded.remove(section) } else { folded.insert(section) }
    }

    /// The section of the folder in view opens when it is folded: what to keep then, and nil when
    /// nothing changes, so a choice in an open section writes nothing.
    public static func showing(_ section: String?, stored: String) -> String? {
        var sections = MacSidebarSections(stored: stored)
        guard let section, !sections.isExpanded(section) else { return nil }
        sections.setExpanded(section, true)
        return sections.stored
    }
}
#endif
