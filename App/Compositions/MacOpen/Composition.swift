// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightGmail
import OutwrightUI

/// The open build's modules on the Mac, as on the phone: the owner's own server and Gmail.
/// What the open daemon does is the daemon's; this is only what the screens show.
enum Composition {
    /// The modules, made after the model: a module reaches the engine through `engine`.
    @MainActor
    static func modules(engine: EngineReach, folder: URL?) -> Modules {
        var modules = Modules()
        modules.helpTopics = AppHelp.topics()
        modules.providers = [GmailProvider()]
        return modules
    }
}
