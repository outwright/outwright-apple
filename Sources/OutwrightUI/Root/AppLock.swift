// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import LocalAuthentication
public import Observation
public import SwiftUI

/// App lock: while the owner has it on, the app asks for Face ID, Touch ID or the passcode each time
/// it comes back to the front, and a cover hides it whenever it is not in the front (the app
/// switcher's picture included). One per app, so every window of an iPad shares one unlock.
@MainActor @Observable
public final class AppLock {
    @ObservationIgnored private let device: any DeviceUnlock
    @ObservationIgnored private let defaults: UserDefaults
    /// The ask under way: one at a time, so the Face ID sheet's own trip out of the front (or a
    /// second iPad window coming forward) never asks again.
    @ObservationIgnored private var asking: Task<Void, Never>?
    /// Moves on each time the app leaves for the background, so an answer to an ask made before it
    /// left opens nothing.
    @ObservationIgnored private var round = 0
    /// Where the app stands; it starts in the front.
    private var phase: ScenePhase = .active

    /// The owner has it on.
    public private(set) var isOn: Bool
    /// The app needs the owner proven before it shows anything.
    public private(set) var isLocked: Bool
    /// The last ask was cancelled or failed: the cover offers Unlock.
    public private(set) var lastAttemptFailed = false

    /// Locked from the start when the owner has it on: a cold launch asks too.
    public init(unlock: any DeviceUnlock = SystemDeviceUnlock(), defaults: UserDefaults = .standard) {
        device = unlock
        self.defaults = defaults
        let turnedOn = defaults.bool(forKey: SettingsKeys.appLock)
        isOn = turnedOn
        isLocked = turnedOn
    }

    /// The cover is up: the app is locked, or not in the front while the lock is on.
    public var isCovered: Bool { isOn && (isLocked || phase != .active) }

    /// Turning it off opens the app; turning it on locks nothing until the app next leaves.
    public func setOn(_ turnedOn: Bool) {
        isOn = turnedOn
        defaults.set(turnedOn, forKey: SettingsKeys.appLock)
        if !turnedOn {
            isLocked = false
            lastAttemptFailed = false
        }
    }

    /// The app moved: in the background it locks; back in the front, locked, it asks.
    public func sceneChanged(to phase: ScenePhase) {
        self.phase = phase
        switch phase {
        case .background:
            round += 1
            asking = nil
            if isOn { isLocked = true }
        case .active:
            if isLocked, asking == nil { startAsking() }
        default:
            break
        }
    }

    /// Asks the owner to prove who they are, unless an ask is already under way.
    public func unlock() async {
        guard isLocked, asking == nil else { return }
        await startAsking().value
    }

    /// The device proves its owner with Touch ID rather than Face ID, so Settings names it.
    static var deviceUsesTouchID: Bool {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType == .touchID
    }

    @discardableResult private func startAsking() -> Task<Void, Never> {
        let asked = round
        let task = Task { [device] in
            let outcome = await device.unlock(reason: L10n.string("Unlock"))
            self.answered(outcome, asked: asked)
        }
        asking = task
        return task
    }

    private func answered(_ outcome: UnlockOutcome, asked: Int) {
        // Asked before the app last left: the next time in the front asks afresh.
        guard asked == round else { return }
        asking = nil
        // Turned off meanwhile: already open.
        guard isLocked else { return }
        if outcome == .unlocked {
            isLocked = false
            lastAttemptFailed = false
        } else {
            lastAttemptFailed = true
        }
    }
}
