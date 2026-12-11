// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Engine
import Foundation
import OutwrightClient

/// The open build's part of the notification extension: each build's spec adds exactly one. The
/// extension runs the open engine (bound by make engine-mobile) on the build's values and the
/// phone's services; nothing else.
enum ExtensionComposition {
    /// The build's values the engine starts with, from the extension's Info.plist.
    static var build: Data { EngineBuild.values(info: Bundle.main.infoDictionary ?? [:]) }

    /// The phone's services for the engine: no sign-in sheet and no neighbours in an extension.
    static func services() -> AppServices? { EngineServices.make() }
}
