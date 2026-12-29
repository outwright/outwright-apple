// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightGmail
import OutwrightHandover
import OutwrightUI

/// The open build's modules: each build's spec adds exactly one composition. The open build
/// carries the owner's own server and Gmail with an app password.
enum Composition {
    /// The modules, made after the model: a module reaches the engine through `engine`.
    @MainActor
    static func modules(engine: EngineReach, folder: URL, hooks: [any LaunchHooks]) -> Modules {
        var modules = Modules()
        modules.helpTopics = AppHelp.topics()
        modules.providers = [GmailProvider()]
        return modules
    }

    /// The handover's parts this build adds to the open ones: none.
    static func handoverParts() -> [any OldSetupPart] { [] }

    /// The client id each OAuth provider of this build signs in with: none.
    static func oauthClientIDs() -> [String: String] { [:] }

    /// The security chip that seals the engine's secrets: none in the open build.
    static func chip() -> (any DeviceChip)? { nil }

    /// The device's own key, by which a build's services know it: none in the open build.
    static func deviceKey() -> (any DeviceKey)? { nil }
}
