// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import SwiftUI

/// A library's licence text, as Settings' Licences shows it: its name is the file's, without
/// `.txt`.
public struct LicenceText: Identifiable, Equatable, Sendable {
    public let name: String
    public let text: String
    public var id: String { name }

    public init(name: String, text: String) {
        self.name = name
        self.text = text
    }

    /// The texts a bundle keeps in its `Licenses` folder, by name: a module's, for `Modules.licences`.
    public static func all(in bundle: Bundle) -> [LicenceText] {
        let urls = bundle.urls(forResourcesWithExtension: "txt", subdirectory: "Licenses") ?? []
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return LicenceText(name: url.deletingPathExtension().lastPathComponent, text: text)
        }
    }
}

/// The licence texts of the libraries the app is made of (the Go engine's modules, Go itself,
/// and the upgrade's GRDB), kept in this module's bundle, as their licences ask of a binary.
enum AppLicenses {
    /// Each text with its name, by name.
    static func all() -> [LicenceText] { LicenceText.all(in: .module) }

    /// The app's texts and those the build's modules add (`Modules.licences`), by name, each name
    /// once.
    static func all(adding added: [LicenceText]) -> [LicenceText] {
        var seen: Set<String> = []
        return (all() + added).filter { seen.insert($0.name).inserted }.sorted { $0.name < $1.name }
    }
}

/// Settings' Licences: each library's licence text, one to a page: the app's and its modules'.
struct LicensesView: View {
    let added: [LicenceText]

    var body: some View {
        List(AppLicenses.all(adding: added)) { entry in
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
