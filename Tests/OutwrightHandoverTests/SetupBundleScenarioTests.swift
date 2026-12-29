// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightHandover

/// The setup bundle: what its file keeps, what it reads from other writers, and what it refuses.
@Suite struct SetupBundleScenarioTests {
    let small = Argon2Parameters(passes: 1, lanes: 1, memoryExponent: 3)

    func bundle(version: Int = 1, parts: [String: SetupBundle.Part]? = nil) -> SetupBundle {
        SetupBundle(
            version: version, created: Date(timeIntervalSince1970: 1_800_000_000), device: "Test phone",
            parts: parts ?? [
                "accounts": .init(version: 1, content: Data("{\"a\":1}".utf8)),
                "keys": .init(version: 1, content: Data("{\"k\":2}".utf8))
            ])
    }

    /// A file a writer that did not check its own limits would write.
    func unchecked(_ json: Data, _ pass: Passphrase) throws -> Data {
        Data(try SymmetricMessage.seal([UInt8](json), passphrase: [UInt8](pass.display.utf8), parameters: small))
    }

    func unchecked(_ document: String, _ pass: Passphrase) throws -> Data {
        try unchecked(Data(document.utf8), pass)
    }

    /// What opening a file gives, the error as a `SetupError`: any other is a compile error.
    func opened(_ file: Data, _ pass: Passphrase) -> Result<SetupBundle, SetupError> {
        do { return .success(try SetupBundle.opened(file, passphrase: pass)) } catch { return .failure(error) }
    }

    @Test(.scenario) func theBundleThroughItsFile() async throws {
        let pass = try Passphrase.generate()

        try await step("the bundle round-trips through its file with a part's title and unknown parts") {
            let original = bundle()
            let file = try original.sealed(passphrase: pass, parameters: small)
            try #expect(SetupBundle.opened(file, passphrase: pass) == original)
            #expect(throws: SetupError.wrongPassphrase) {
                try SetupBundle.opened(file, passphrase: try Passphrase.generate())
            }

            var parts = original.parts
            parts["future"] = .init(version: 9, title: "Future things", content: Data("{}".utf8))
            let future = try bundle(parts: parts).sealed(passphrase: pass, parameters: small)
            let opened = try SetupBundle.opened(future, passphrase: pass)
            #expect(opened.parts["future"]?.version == 9)
            #expect(opened.parts["future"]?.title == "Future things")
        }

        try await step("created is written in whole seconds and read with fractional seconds and offsets") {
            var original = bundle()
            original.created = Date(timeIntervalSince1970: 1_800_000_000.75)
            let file = try original.sealed(passphrase: pass, parameters: small)
            let plain = try SymmetricMessage.open([UInt8](file), passphrase: [UInt8](pass.display.utf8))
            let json = try #require(try JSONSerialization.jsonObject(with: Data(plain)) as? [String: Any])
            try #expect(#require(json["created"] as? String).contains(".") == false)

            // A writer that keeps fractional seconds or an offset (Go's RFC 3339 with nanoseconds).
            let dates = [
                "2027-01-15T08:00:00Z": 1_800_000_000.0, "2027-01-15T08:00:00.5Z": 1_800_000_000.5,
                "2027-01-15T08:00:00.123456789Z": 1_800_000_000.123, "2027-01-15T09:00:00+01:00": 1_800_000_000.0
            ]
            for (text, expected) in dates {
                let file = try unchecked(#"{"version":1,"created":"\#(text)","device":"x","parts":{}}"#, pass)
                let created = try SetupBundle.opened(file, passphrase: pass).created.timeIntervalSince1970
                #expect(abs(created - expected) < 0.001, "\(text)")
            }
        }

        try await step("a newer version, too many parts and a part over the cap are refused, by reader and writer") {
            let newer = try bundle(version: 2).sealed(passphrase: pass, parameters: small)
            #expect(throws: SetupError.unsupported) { try SetupBundle.opened(newer, passphrase: pass) }

            var many: [String: SetupBundle.Part] = [:]
            for index in 0..<65 { many["p\(index)"] = .init(version: 1, content: Data()) }
            let big = ["big": SetupBundle.Part(version: 1, content: Data(count: SetupBundle.maxPartSize + 1))]
            for parts in [many, big] {
                #expect(throws: SetupError.tooLarge) { try bundle(parts: parts).sealed(passphrase: pass, parameters: small) }
                let document = try JSONEncoder().encode([
                    "version": AnyEncodable(1), "created": .init("2027-01-15T08:00:00Z"), "device": .init("x"),
                    "parts": .init(parts)
                ])
                #expect(throws: SetupError.tooLarge) {
                    try SetupBundle.opened(try unchecked(document, pass), passphrase: pass)
                }
            }
        }

        try await step("not JSON is malformed, and opened only throws a SetupError or returns a bundle") {
            let notJSON = Data(try SymmetricMessage.seal([1, 2, 3], passphrase: [UInt8](pass.display.utf8), parameters: small))
            #expect(throws: SetupError.malformed) { try SetupBundle.opened(notJSON, passphrase: pass) }

            let head = "\"created\":\"2027-01-15T08:00:00Z\",\"device\":\"x\""
            let documents: [String] = [
                "", "null", "[]", "42", "\"x\"", "{}",
                "{\"version\":\"1\",\(head),\"parts\":{}}",
                "{\"version\":99999999999999999999,\(head),\"parts\":{}}",
                "{\"version\":-5,\(head),\"parts\":{}}",
                "{\"version\":1,\"created\":\"yesterday\",\"device\":\"x\",\"parts\":{}}",
                "{\"version\":1,\(head),\"parts\":[]}",
                "{\"version\":1,\(head),\"parts\":{\"a\":{\"version\":1,\"content\":\"!!!not base64\"}}}",
                "{\"version\":1,\(head),\"parts\":{\"a\":{\"version\":1}}}",
                "{\"version\":1,\(head),\"parts\":{\"a\":null}}",
                String(repeating: "[", count: 5000), String(repeating: "{\"a\":", count: 5000),
                "{\"version\":1,\(head),\"parts\":{\"a\":{\"version\":1,\"content\":\"AAAA\"}}}"
            ]
            for document in documents {
                let file = try unchecked(document, pass)
                let outcome = opened(file, pass)
                if case .success(let opened) = outcome {
                    #expect(opened.version >= 1 && opened.version <= SetupBundle.currentVersion)
                }
            }
            for junk in [Data(), Data([0xC3]), Data("not a setup file".utf8), Data(repeating: 0xFF, count: 300)] {
                let outcome = opened(junk, pass)
                if case .success = outcome { Issue.record("junk opened as a bundle") }
            }
        }
    }
}
