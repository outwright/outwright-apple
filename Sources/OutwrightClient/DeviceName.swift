// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The phone's name as a setup carries it: "iPhone" or "iPad", as iOS names the device to an app
/// without the user-assigned-name entitlement (`UIDevice.name` gives no more), read from the model
/// identifier so it is safe from the engine's threads (`PlatformCodes.deviceName`).
public enum DeviceName {
    /// This device's name.
    public static func current() -> String {
        current(environment: ProcessInfo.processInfo.environment)
    }

    /// The name from the simulator's `SIMULATOR_MODEL_IDENTIFIER` in environment, else from
    /// `hw.machine`.
    public static func current(environment: [String: String]) -> String {
        let simulated = environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        return PlatformCodes.deviceName(model: simulated.isEmpty ? machine() : simulated)
    }

    /// `hw.machine`: "iPhone15,2" on a phone.
    private static func machine() -> String {
        var size = 0
        guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 0, size <= 256 else { return "" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.machine", &bytes, &size, nil, 0) == 0 else { return "" }
        return String(bytes: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8) ?? ""
    }
}
