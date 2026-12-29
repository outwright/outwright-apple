// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

/// What the phone's neighbours are found by: their addresses as the engine dials them, and the
/// device named by its family.
@Suite struct NeighbourScenarioTests {
    /// A `sockaddr_in` as NetService gives it.
    private func ipv4(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8, port: UInt16) -> Data {
        Data([16, 2, UInt8(port >> 8), UInt8(port & 0xFF), a, b, c, d] + [UInt8](repeating: 0, count: 8))
    }

    /// A `sockaddr_in6` as NetService gives it, its scope id little-endian.
    private func ipv6(_ octets: [UInt8], scope: UInt32 = 0, port: UInt16) -> Data {
        let scopeBytes = [UInt8(scope & 0xFF), UInt8(scope >> 8 & 0xFF), UInt8(scope >> 16 & 0xFF), UInt8(scope >> 24)]
        return Data([28, 30, UInt8(port >> 8), UInt8(port & 0xFF), 0, 0, 0, 0] + octets + scopeBytes)
    }

    private let interfaces: [UInt32: String] = [4: "en0", 9: "awdl0"]
    private var zone: (UInt32) -> String? { { interfaces[$0] } }

    private let linkLocal: [UInt8] = [0xFE, 0x80, 0, 0, 0, 0, 0, 0, 0x10, 0x2F, 0, 0, 0, 0, 0, 0x01]
    private let routable: [UInt8] = [0x20, 0x01, 0x0D, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x07]

    @Test(.scenario) func neighbourAddressesAndTheDevice() async throws {
        try await step("every address is given as the engine dials it, best first, a link-local one with an unnamed interface carries its index") {
            let found = PlatformCodes.neighbourAddresses(
                [
                    ipv6(linkLocal, scope: 9, port: 50_001), ipv6(linkLocal, scope: 4, port: 50_001),
                    ipv6(routable, port: 50_001), ipv4(192, 0, 2, 7, port: 50_001)
                ], zone: zone)
            #expect(found.map(\.host) == ["192.0.2.7", "2001:db8::7", "fe80::102f:0:0:1%en0", "fe80::102f:0:0:1%awdl0"])
            #expect(found.allSatisfy { $0.port == 50_001 })
            let unnamed = PlatformCodes.neighbourAddresses([ipv6(linkLocal, scope: 12, port: 7)], zone: zone)
            #expect(unnamed == [PlatformCodes.NeighbourAddress(host: "fe80::102f:0:0:1%12", port: 7)])
        }

        try await step("what cannot be dialled is left out") {
            let found = PlatformCodes.neighbourAddresses(
                [
                    Data(), Data([16, 2, 0]), ipv4(192, 0, 2, 7, port: 0), ipv6(linkLocal, scope: 0, port: 7),
                    Data([16, 1, 0, 7, 1, 2, 3, 4]), ipv4(192, 0, 2, 7, port: 9), ipv4(192, 0, 2, 7, port: 9)
                ], zone: zone)
            #expect(found == [PlatformCodes.NeighbourAddress(host: "192.0.2.7", port: 9)])
        }

        try await step("the device is named by its family, the simulator by the model it simulates") {
            #expect(PlatformCodes.deviceName(model: "iPhone15,2") == "iPhone")
            #expect(PlatformCodes.deviceName(model: "iPad13,1") == "iPad")
            #expect(PlatformCodes.deviceName(model: "iPod9,1") == "iPod")
            // A Mac, or anything unknown, is named by the engine.
            for unknown in ["arm64", "iPhoneX", ""] { #expect(PlatformCodes.deviceName(model: unknown).isEmpty) }
            #expect(DeviceName.current(environment: ["SIMULATOR_MODEL_IDENTIFIER": "iPad13,1"]) == "iPad")
            #expect(DeviceName.current(environment: ["SIMULATOR_MODEL_IDENTIFIER": "iPhone17,1"]) == "iPhone")
        }

        try await step("a failed resolution is retried across the whole scan and then stops") {
            var spent = PlatformCodes.resolveTimeout
            var failures = 0
            while let pause = PlatformCodes.resolveRetry(afterFailures: failures + 1) {
                failures += 1
                #expect(pause > 0)
                spent += pause + PlatformCodes.resolveTimeout
                #expect(failures < 100, "never stops trying")
                if failures >= 100 { break }
            }
            #expect(failures > 0)
            // The scanning device looks for 30 seconds: the tries fill them.
            #expect(spent >= 30)
            #expect(PlatformCodes.resolveRetry(afterFailures: 0) == nil)
            #expect(PlatformCodes.resolveRetry(afterFailures: -1) == nil)
        }
    }
}
