// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import SwiftUI

/// The licence texts of the libraries the app is made of (the Go engine's modules, Go itself,
/// and the upgrade's GRDB), kept in this module's bundle, as their licences ask of a binary.
enum AppLicenses {
    struct Entry: Identifiable {
        let name: String
        let text: String
        var id: String { name }
    }

    /// Each text with its name (the file's, without `.txt`), by name.
    static func all() -> [Entry] {
        let urls = Bundle.module.urls(forResourcesWithExtension: "txt", subdirectory: "Licenses") ?? []
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return Entry(name: url.deletingPathExtension().lastPathComponent, text: text)
        }
    }
}

/// Settings' Licences: each library's licence text, one to a page.
struct LicensesView: View {
    var body: some View {
        List(AppLicenses.all()) { entry in
            NavigationLink {
                ScrollView { Text(verbatim: entry.text).font(.footnote.monospaced()).padding() }
                    .navigationTitle(Text(verbatim: entry.name))
                    .inlineNavigationTitle()
            } label: {
                Text(verbatim: entry.name)
            }
        }
        .navigationTitle(Text(ui: "Licences"))
        .inlineNavigationTitle()
    }
}
