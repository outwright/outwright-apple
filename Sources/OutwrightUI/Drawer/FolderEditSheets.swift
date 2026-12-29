// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// A folder sheet the drawer shows: a name to give, or a place to move to.
enum FolderSheet: Identifiable {
    /// A new folder under `parent` (nil: at the top) of the engine's `account`.
    case create(parent: MailFolder?, account: String)
    case rename(MailFolder)
    case move(MailFolder)

    var id: String {
        switch self {
        case let .create(parent, account): "create-\(parent?.id ?? "")-\(account)"
        case let .rename(folder): "rename-\(folder.id)"
        case let .move(folder): "move-\(folder.id)"
        }
    }
}

/// Asks for a folder's name; `save` gives the problem to show, or nil when it went through.
struct FolderNameSheet: View {
    let title: String
    let initial: String
    let save: (String) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var problem: String?
    @State private var isSaving = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text: $name) { Text(ui: "Folder name") }
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit { Task { await commit() } }
                        .accessibilityIdentifier("folderEdit.name")
                } footer: {
                    if let problem {
                        Text(problem).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(Text(title))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text(ui: "Cancel") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await commit() }
                    } label: {
                        Text(ui: "Save")
                    }
                    .disabled(isSaving || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("folderEdit.save")
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            name = initial
            focused = true
        }
    }

    private func commit() async {
        guard !isSaving else { return }
        isSaving = true
        problem = await save(name)
        isSaving = false
        if problem == nil {
            dismiss()
        }
    }
}

/// Where to move a folder: the top of the account, or under one of its folders.
struct FolderMoveSheet: View {
    let destinations: [MailFolderNode]
    @Environment(\.dismiss) private var dismiss
    @State private var picking: FolderMovePick

    init(destinations: [MailFolderNode], choose: @escaping (MailFolder?) async -> String?) {
        self.destinations = destinations
        _picking = State(initialValue: FolderMovePick(choose: choose))
    }

    var body: some View {
        NavigationStack {
            List {
                if let problem = picking.problem {
                    Text(problem).foregroundStyle(.red)
                }
                Button {
                    Task { await pick(nil) }
                } label: {
                    Label(L10n.string("Top level"), systemImage: Icons.folder(MailFolderKind.other))
                }
                .accessibilityIdentifier("folderMove.top")
                ForEach(destinations) { node in
                    Button {
                        Task { await pick(node.folder) }
                    } label: {
                        Label(FolderNames.name(node.folder), systemImage: Icons.folder(node.folder.kind))
                            .padding(.leading, CGFloat(node.indent + 1) * 20)
                    }
                    .accessibilityIdentifier("folderMove.row")
                }
            }
            .navigationTitle(Text(ui: "Move folder to"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text(ui: "Cancel") }
                }
            }
        }
    }

    private func pick(_ folder: MailFolder?) async {
        if await picking.pick(folder) {
            dismiss()
        }
    }
}

/// The place chosen in the move sheet, the move sent to the engine; the problem it gave, shown.
@MainActor @Observable
final class FolderMovePick {
    private(set) var problem: String?
    /// A move is on its way: another tap meanwhile sends none.
    @ObservationIgnored private var moving = false
    @ObservationIgnored private let choose: (MailFolder?) async -> String?

    init(choose: @escaping (MailFolder?) async -> String?) {
        self.choose = choose
    }

    /// Moves the folder under `folder` (nil: to the top); true when it moved and the sheet closes.
    func pick(_ folder: MailFolder?) async -> Bool {
        guard !moving else { return false }
        moving = true
        defer { moving = false }
        problem = await choose(folder)
        return problem == nil
    }
}

extension DeleteWarning {
    /// The confirmation's message for deleting `name`.
    func message(_ name: String) -> String {
        let question = String(format: L10n.string("Delete “%@” and everything in it?"), name)
        let loss = switch self {
        case let .count(count):
            String.localizedStringWithFormat(L10n.string("%lld messages will be deleted for good."), Int64(count))
        case .unknown:
            L10n.string("All its messages will be deleted for good.")
        }
        return question + " " + loss
    }
}
