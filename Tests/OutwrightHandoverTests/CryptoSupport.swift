// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

@testable import OutwrightHandover

/// The bytes of a hex text, spaces and line breaks ignored.
func hexBytes(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var high: UInt8?
    for c in s.utf8 {
        let v: UInt8
        switch c {
        case 48...57: v = c - 48
        case 97...102: v = c - 87
        default: continue
        }
        if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
    }
    return out
}

/// `body` as one packet in partial lengths: a 512-octet part, 256-octet parts while more than 256 are left, and a
/// final definite length.
func partiallyEncoded(type: UInt8, body: [UInt8]) throws -> [UInt8] {
    var out: [UInt8] = [0xC0 | type, 0xE9] + body.prefix(512)
    var rest = Array(body.dropFirst(512))
    while rest.count > 256 {
        out += [0xE8] + rest.prefix(256)
        rest.removeFirst(256)
    }
    return try out + Packets.write(type: type, body: rest).dropFirst()
}

/// Encodes a value without the writer's checks.
struct AnyEncodable: Encodable {
    private let encode: @Sendable (any Encoder) throws -> Void
    init<T: Encodable & Sendable>(_ value: T) { encode = { try value.encode(to: $0) } }
    func encode(to encoder: any Encoder) throws { try encode(encoder) }
}

/// What the message fuzz tests seal with: the smallest valid Argon2 parameters, so a run does not
/// spend its time deriving keys.
enum SymmetricMessageTests {
    static let tiny = Argon2Parameters(passes: 1, lanes: 1, memoryExponent: 3)
    static let passphrase = Array("correct horse battery staple".utf8)
}
