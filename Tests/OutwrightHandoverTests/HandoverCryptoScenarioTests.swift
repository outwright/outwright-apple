// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightHandover

/// What a setup file's crypto is built on: Argon2id, BLAKE2b, OpenPGP packets and the passphrase.
@Suite struct HandoverCryptoScenarioTests {
    @Test(.scenario) func theBuildingBlocksOfASetupFile() async throws {
        try await step("Argon2id matches RFC 9106, is deterministic and gives long outputs") {
            let parameters = Argon2Parameters(passes: 3, lanes: 4, memoryExponent: 5)
            let tag = try Argon2id.derive(
                password: [UInt8](repeating: 1, count: 32), salt: [UInt8](repeating: 2, count: 16),
                parameters: parameters, length: 32,
                secret: [UInt8](repeating: 3, count: 8), associatedData: [UInt8](repeating: 4, count: 12))
            #expect(tag == hexBytes("0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659"))

            let small = Argon2Parameters(passes: 1, lanes: 2, memoryExponent: 4)
            let salt = [UInt8](repeating: 9, count: 16)
            let a = try Argon2id.derive(password: Array("pw".utf8), salt: salt, parameters: small, length: 32)
            let b = try Argon2id.derive(password: Array("pw".utf8), salt: salt, parameters: small, length: 32)
            var other = salt
            other[0] ^= 1
            let c = try Argon2id.derive(password: Array("pw".utf8), salt: other, parameters: small, length: 32)
            #expect(a == b)
            #expect(a != c)
            let long = try Argon2id.derive(
                password: [1], salt: [UInt8](repeating: 0, count: 8),
                parameters: Argon2Parameters(passes: 1, lanes: 1, memoryExponent: 3), length: 100)
            #expect(long.count == 100)
        }

        try await step("huge memory is refused, and validated never accepts a value out of range") {
            #expect(throws: SetupError.tooLarge) { try Argon2Parameters(passes: 3, lanes: 4, memoryExponent: 19).validated() }
            #expect(throws: SetupError.tooLarge) { try Argon2Parameters(passes: 11, lanes: 4, memoryExponent: 16).validated() }
            #expect(throws: SetupError.tooLarge) { try Argon2Parameters(passes: 3, lanes: 9, memoryExponent: 16).validated() }
            #expect(throws: SetupError.malformed) { try Argon2Parameters(passes: 3, lanes: 0, memoryExponent: 16).validated() }
            #expect(throws: SetupError.malformed) { try Argon2Parameters(passes: 0, lanes: 4, memoryExponent: 16).validated() }
            #expect(throws: SetupError.malformed) { try Argon2Parameters(passes: 3, lanes: 4, memoryExponent: 2).validated() }
            #expect(throws: SetupError.tooLarge) {
                try Argon2id.derive(
                    password: [], salt: [UInt8](repeating: 0, count: 16),
                    parameters: Argon2Parameters(passes: 3, lanes: 4, memoryExponent: 19), length: 32)
            }
            try #expect(Argon2Parameters.writer.validated() == Argon2Parameters.writer)
            // Every lanes and exponent value, with the passes values around the cap and the extremes.
            for passes in [0, 1, 10, 11, 255] as [UInt8] {
                for lanes in UInt8.min...UInt8.max {
                    for exponent in UInt8.min...UInt8.max {
                        let parameters = Argon2Parameters(passes: passes, lanes: lanes, memoryExponent: exponent)
                        guard let accepted = try? parameters.validated() else { continue }
                        #expect(accepted == parameters)
                        #expect((1...10).contains(passes) && (1...8).contains(lanes) && exponent <= 18)
                        #expect((1 << Int(exponent)) >= 8 * Int(lanes))
                    }
                }
            }
        }

        try await step("BLAKE2b matches RFC 7693, refuses bad lengths and handles block boundaries") {
            let digest = try Blake2b.hash(Array("abc".utf8), outputLength: 64)
            #expect(digest == hexBytes(
                "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d1"
                + "7d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923"))
            #expect(throws: SetupError.malformed) { try Blake2b.hash([], outputLength: 0) }
            #expect(throws: SetupError.malformed) { try Blake2b.hash([], outputLength: 65) }
            var seen = Set<[UInt8]>()
            for n in [0, 1, 127, 128, 129, 255, 256, 257] {
                seen.insert(try Blake2b.hash([UInt8](repeating: 7, count: n), outputLength: 32))
            }
            #expect(seen.count == 8)
        }

        try await step("packets read what is written, and join partial-length bodies") {
            for count in [0, 191, 192, 8383, 8384, 70_000] {
                let body = (0..<count).map { UInt8(truncatingIfNeeded: $0) }
                let packets = try Packets.read(Packets.write(type: 11, body: body), maxPackets: 1)
                #expect(packets == [Packet(type: 11, body: body[...])])
            }
            let body = (0..<1_500).map { UInt8(truncatingIfNeeded: $0 &* 7) }
            for type: UInt8 in [18, 11] {
                let packets = try Packets.read(partiallyEncoded(type: type, body: body), maxPackets: 1)
                #expect(packets.count == 1)
                #expect(packets.first?.type == type)
                #expect(packets.first.map { Array($0.body) } == body)
            }
        }

        try await step("a first partial under 512 octets, partial lengths on non-data packets and extra packets are refused") {
            // A 256-octet partial (0xE8), then a final 1-octet length.
            let short = [0xC0 | 11, 0xE8] + [UInt8](repeating: 1, count: 256) + [0x01, 0x02]
            #expect(throws: SetupError.malformed) { try Packets.read(short, maxPackets: 1) }
            for type: UInt8 in [3, 21] {  // SKESK, padding
                let bytes = [0xC0 | type, 0xE9] + [UInt8](repeating: 1, count: 512) + [0x00]
                #expect(throws: SetupError.malformed) { try Packets.read(bytes, maxPackets: 1) }
            }
            let two = try Packets.write(type: 21, body: []) + Packets.write(type: 21, body: [])
            #expect(throws: SetupError.unsupported) { try Packets.read(two, maxPackets: 1) }
        }

        try await step("the passphrase list has 7776 unique words and a generated one has eight of them") {
            let words = try WordList.words()
            #expect(words.count == 7776)
            #expect(Set(words).count == 7776)
            let pass = try Passphrase.generate()
            #expect(pass.words.count == 8)
            #expect(pass.words.allSatisfy { Set(words).contains($0) })
            try #expect(Passphrase.generate() != pass)
        }

        try await step("a typed passphrase forgives case and spacing, refuses unlisted words and a wrong count") {
            let pass = try Passphrase.generate()
            let messy = "  " + pass.words.map { $0.uppercased() }.joined(separator: " -  ") + " "
            try #expect(Passphrase(typed: messy) == pass)
            try #expect(Passphrase(typed: pass.display) == pass)
            #expect(throws: SetupError.malformed) { try Passphrase(typed: "zzzz-abacus-abdomen-abdominal-abide-abiding") }
            #expect(throws: SetupError.malformed) { try Passphrase(typed: "abacus abdomen") }
            // Six words, as passphrases had before, still read.
            try #expect(Passphrase(typed: "Abacus abdomen abdominal abide abiding ability").display
                == "abacus-abdomen-abdominal-abide-abiding-ability")
        }

        try await step("generated passphrases hold no hyphenated word, and printing never shows the words") {
            let choices = try Passphrase.choices()
            #expect(!choices.isEmpty && choices.allSatisfy { !$0.contains("-") })
            #expect(Set(try WordList.words()).subtracting(choices).allSatisfy { $0.contains("-") })
            let passphrase = try Passphrase.generate()
            var dumped = ""
            dump(passphrase, to: &dumped)
            for shown in [String(describing: passphrase), String(reflecting: passphrase), "\(passphrase)", dumped] {
                let tokens = Set(shown.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
                #expect(tokens.isDisjoint(with: passphrase.words))
            }
        }
    }
}
