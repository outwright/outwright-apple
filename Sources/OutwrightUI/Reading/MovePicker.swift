// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import SwiftUI

/// Move: the account's other folders.
/// One folder the move picker offers, by the engine's id.
struct MoveChoice: Identifiable {
    let id: String
    let name: String
    let icon: String
    let indent: Int

    init(_ node: MailFolderNode) {
        id = node.folder.id
        name = FolderNames.name(node.folder)
        icon = Icons.folder(node.folder.kind)
        indent = node.indent
    }

}

struct MovePicker: View {
    let choices: [MoveChoice]
    /// Makes a new folder in the mail's account, to move the mail into; nil: not offered.
    var newFolder: ((String) async -> MailFolderOutcome)?
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isNaming = false

    var body: some View {
        NavigationStack {
            List {
                if newFolder != nil {
                    Button {
                        isNaming = true
                    } label: {
                        Label(L10n.string("New folder"), systemImage: Icons.newFolder)
                    }
                    .accessibilityIdentifier("move.newFolder")
                }
                ForEach(choices) { choice in
                    Button {
                        choose(choice.id)
                        dismiss()
                    } label: {
                        Label(choice.name, systemImage: choice.icon)
                            .padding(.leading, CGFloat(choice.indent) * 20)
                    }
                }
            }
            .navigationTitle(Text(ui: "Move to"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text(ui: "Cancel") }
                }
            }
            .closesForQuit($isNaming)
            .sheet(isPresented: $isNaming) {
                FolderNameSheet(title: L10n.string("New folder"), initial: "") { name in
                    guard let newFolder else { return nil }
                    switch await newFolder(name) {
                    case let .done(made):
                        choose(made)
                        dismiss()
                        return nil
                    case let .problem(problem):
                        return problem
                    }
                }
            }
        }
    }
}
