// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightHandover

/// A setup file of random bytes, sealed or not: opening it gives a bundle or a `SetupError`.
@Suite struct SetupBundleFuzzTests {
    let small = Argon2Parameters(passes: 1, lanes: 1, memoryExponent: 10)

    @Test func openedOnlyThrowsSetupErrorOrReturnsABundle() throws {
        let pass = try Passphrase.generate()
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<40 {
            let plain = (0..<Int.random(in: 0..<200, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            let file = Data(try SymmetricMessage.seal(plain, passphrase: [UInt8](pass.display.utf8), parameters: small))
            do {
                let bundle = try SetupBundle.opened(file, passphrase: pass)
                #expect(bundle.version >= 1 && bundle.version <= SetupBundle.currentVersion)
            } catch {
                _ = error as SetupError
            }
        }
        // Random bytes that are not a message at all.
        for _ in 0..<40 {
            let junk = Data((0..<Int.random(in: 0..<300, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) })
            do { _ = try SetupBundle.opened(junk, passphrase: pass) } catch { _ = error as SetupError }
        }
    }
}
