// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import SwiftUI

extension ComposeModel {
    /// Whether a drop holds files at all; one of only web links (dragged from a browser) is not
    /// compose's to take.
    nonisolated static func holdsFiles(_ urls: [URL]) -> Bool {
        urls.contains(where: \.isFileURL)
    }

    /// The files a drop holds that can be attached: plain files with something in them. A folder, a
    /// symbolic link (which could point anywhere) and an empty or missing file are refused; what is
    /// not a file (a web link) is no file refused, only left alone.
    nonisolated static func droppable(_ urls: [URL]) -> (accepted: [URL], refused: Int) {
        let files = urls.filter(\.isFileURL)
        var accepted: [URL] = []
        for url in files {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard let values, values.isRegularFile == true, values.isSymbolicLink != true,
                (values.fileSize ?? 0) > 0
            else { continue }
            accepted.append(url)
        }
        return (accepted, files.count - accepted.count)
    }

    /// Attaches the files dropped through the same attaching as a pick, its size rule and its limit of
    /// files at once; what was refused or left out is counted for the one alert compose shows.
    func attachDropped(_ urls: [URL]) async -> AttachFailures {
        let (accepted, refused) = Self.droppable(urls)
        var failures = await attachFiles(accepted)
        failures.unreadable += refused
        return failures
    }
}

/// Files dropped on a message being written, where the platform has windows to drag between (the
/// Mac): attached as a pick is, and what was not is said in the same alert.
struct DropsFiles: ViewModifier {
    let enabled: Bool
    let model: ComposeModel
    @State private var failures: ComposeModel.AttachFailures?

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content
                .dropDestination(for: URL.self) { urls, _ in
                    guard ComposeModel.holdsFiles(urls) else { return false }
                    Task {
                        let failed = await model.attachDropped(urls)
                        if !failed.isEmpty { failures = failed }
                    }
                    return true
                }
                .closesForQuit($failures)
                .alert(
                    Text(ui: "Not everything was added"), isPresented: Binding(presenting: $failures),
                    presenting: failures
                ) { _ in
                    Button { failures = nil } label: { Text(ui: "OK") }
                } message: { failed in
                    Text(verbatim: ComposeToolbar.explanation(failed))
                }
        } else {
            content
        }
    }
}

/// An address dragged out of a message, where there are windows to drop it in (the Mac): its text, as a
/// recipient field reads it.
struct DraggableAddress: ViewModifier {
    let address: MailAddress
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.draggable(Self.text(address))
        } else {
            content
        }
    }

    /// `Name <address>`, or the address alone when it has no name; a name the recipient field could
    /// not read back is left out.
    static func text(_ address: MailAddress) -> String {
        guard let name = address.name?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
            !name.contains(where: { "<>\",;".contains($0) || $0.isNewline })
        else { return address.email }
        return "\(name) <\(address.email)>"
    }
}

extension RecipientParser {
    /// Text dropped on a recipient line (each item an address, `Name <address>`, or several of them),
    /// as the people it names; none when nothing in it is an address.
    static func dropped<A: RecipientAddress>(_ items: [String], as type: A.Type) -> [A] {
        split(items.joined(separator: ", "), as: A.self).addresses
    }
}
