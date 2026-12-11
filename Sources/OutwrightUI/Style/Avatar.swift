// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Initials on a colour derived from the address, the same on every launch and device.
struct Avatar: View {
    var name: String?
    var email: String
    var size: CGFloat = 40
    /// An account's own colour, when the avatar stands for an account.
    var colorIndex: Int?
    /// The letters to show, when not the name's: an account's badge (`EngineAccount.badgeInitials`).
    var initials: String?

    /// The account's badge: its initials on its colour.
    init(account: EngineAccount, size: CGFloat) {
        self.init(name: account.name, email: account.address, size: size, colorIndex: account.color,
                  initials: account.badgeInitials)
    }

    init(name: String?, email: String, size: CGFloat = 40, colorIndex: Int? = nil, initials: String? = nil) {
        self.name = name
        self.email = email
        self.size = size
        self.colorIndex = colorIndex
        self.initials = initials
    }

    var body: some View {
        Circle()
            .fill(Theme.avatarColor(colorIndex ?? Self.colorIndex(for: email)))
            .frame(width: size, height: size)
            .overlay {
                // Three letters shrink to fit the circle.
                Text(verbatim: initials ?? Self.initials(name: name, email: email))
                    .font(.system(size: size * 0.38, weight: .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, size * 0.12)
                    .foregroundStyle(Theme.onSwatch)
            }
            .accessibilityHidden(true)
    }

    /// FNV-1a over the lower-case address: stable, unlike `hashValue`.
    static func colorIndex(for email: String) -> Int {
        var hash: UInt32 = 2_166_136_261
        for byte in email.lowercased().utf8 {
            hash = (hash ^ UInt32(byte)) &* 16_777_619
        }
        return Int(hash % UInt32(Theme.avatarColors.count))
    }

    /// Up to two letters: first and last word of the name, else the address's first letter. With
    /// `numbers`, a word may start with a digit too (an account called after 42letters.com).
    nonisolated static func initials(name: String?, email: String, numbers: Bool = false) -> String {
        let words = (name ?? "")
            .split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "(" || $0 == ")" })
            .filter { $0.first?.isLetter == true || numbers && $0.first?.isNumber == true }
        if let first = words.first?.first {
            if words.count > 1, let last = words.last?.first {
                return String([first, last]).uppercased()
            }
            return String(first).uppercased()
        }
        return email.first.map { String($0).uppercased() } ?? "?"
    }
}
