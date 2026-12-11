// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// A person by name and address, as search and the event editor suggest them. Equality is the
/// address alone, ignoring case.
public struct Address: Hashable, Sendable {
    public var name: String?
    public var email: String

    public init(name: String?, email: String) {
        self.name = name
        self.email = email
    }

    public static func == (lhs: Address, rhs: Address) -> Bool {
        lhs.email.lowercased() == rhs.email.lowercased()
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(email.lowercased())
    }
}
