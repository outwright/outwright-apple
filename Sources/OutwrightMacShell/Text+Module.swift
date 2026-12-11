// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

extension Text {
    /// Interface text from this module's String Catalog.
    init(mac key: LocalizedStringKey) {
        self.init(key, bundle: .module)
    }
}
