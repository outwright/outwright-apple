// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI

extension FocusedValues {
    /// The message being written in the window in front, for the Mac's Format menu.
    @Entry var composeFormatting: ComposeModel?
}

/// The Format menu's items that act alone (the menus of styles, fonts, sizes and colours pick from
/// the format row's lists), with the shortcuts Mac apps give them.
enum FormatMenuAction: CaseIterable {
    case bold, italic, underline, strikethrough, bigger, smaller, alignLeft, centre, alignRight, indent, outdent
    case bulletList, numberedList, addLink, clearFormatting

    var label: LocalizedStringKey {
        switch self {
        case .bold: "Bold"
        case .italic: "Italic"
        case .underline: "Underline"
        case .strikethrough: "Strikethrough"
        case .bigger: "Bigger"
        case .smaller: "Smaller"
        case .alignLeft: "Align left"
        case .centre: "Centre"
        case .alignRight: "Align right"
        case .indent: "Indent"
        case .outdent: "Outdent"
        case .bulletList: "Bulleted list"
        case .numberedList: "Numbered list"
        case .addLink: "Add Link…"
        case .clearFormatting: "Clear formatting"
        }
    }

    var shortcut: KeyboardShortcut? {
        switch self {
        case .bold: KeyboardShortcut("b")
        case .italic: KeyboardShortcut("i")
        case .underline: KeyboardShortcut("u")
        case .bigger: KeyboardShortcut("+")
        case .smaller: KeyboardShortcut("-")
        case .alignLeft: KeyboardShortcut("{")
        case .centre: KeyboardShortcut("|")
        case .alignRight: KeyboardShortcut("}")
        case .indent: KeyboardShortcut("]")
        case .outdent: KeyboardShortcut("[")
        case .addLink: KeyboardShortcut("k")
        case .strikethrough, .bulletList, .numberedList, .clearFormatting: nil
        }
    }

    /// Whether the item acts now: only while the owner writes in the body (never on the body unseen
    /// from To or Subject), and Outdent only where there is an indent to take back, never out of a quote.
    @MainActor func isEnabled(on model: ComposeModel) -> Bool {
        guard model.isWriting else { return false }
        return self != .outdent || model.selection.indented
    }

    /// The command an item applies as it is, the items of the format row's.
    private static let commands: [FormatMenuAction: EditorCommand] = [
        .bold: .bold, .italic: .italic, .underline: .underline, .strikethrough: .strikethrough,
        .alignLeft: .align(.left), .centre: .align(.centre), .alignRight: .align(.right), .indent: .indent,
        .outdent: .outdent, .bulletList: .bulletList, .numberedList: .numberedList, .clearFormatting: .clearFormatting
    ]

    @MainActor func perform(on model: ComposeModel) {
        switch self {
        case .bigger: model.stepSize(bigger: true)
        case .smaller: model.stepSize(bigger: false)
        case .addLink: model.askForLink()
        default: if let command = Self.commands[self] { model.format(command) }
        }
    }
}

/// The Mac's Format menu, acting on the message being written in the window in front; off while
/// none is.
public struct ComposeFormatMenu: View {
    @FocusedValue(\.composeFormatting) private var model

    public init() {}

    public var body: some View {
        item(.bold)
        item(.italic)
        item(.underline)
        item(.strikethrough)
        Divider()
        picker("Style", \.style, { .style($0 ?? .normal) }, choices: {
            ForEach(TextStyle.allCases, id: \.self) { Text(ui: $0.label).tag(TextStyle?.some($0)) }
        })
        picker("Font", \.font, { .font($0) }, choices: {
            Text(ui: "Default").tag(EditorFont?.none)
            ForEach(EditorFont.allCases, id: \.self) { Text(verbatim: $0.name).tag(EditorFont?.some($0)) }
        })
        picker("Size", \.size, { .size($0) }, choices: {
            ForEach(TextSize.allCases, id: \.self) { Text(ui: $0.label).tag($0) }
        })
        item(.bigger)
        item(.smaller)
        picker("Text colour", \.colour, { .colour($0) }, choices: {
            Text(ui: "Automatic").tag(TextColour?.none)
            ForEach(TextColour.allCases, id: \.self) { Text(ui: $0.label).tag(TextColour?.some($0)) }
        })
        Divider()
        item(.alignLeft)
        item(.centre)
        item(.alignRight)
        item(.indent)
        item(.outdent)
        Divider()
        item(.bulletList)
        item(.numberedList)
        item(.addLink)
        item(.clearFormatting)
    }

    private func item(_ action: FormatMenuAction) -> some View {
        Button { if let model { action.perform(on: model) } } label: { Text(ui: action.label) }
            .keyboardShortcut(action.shortcut)
            .disabled(model.map(action.isEnabled(on:)) != true)
    }

    /// A submenu of choices, ticked on the selection's.
    private func picker<Value: Hashable, Choices: View>(
        _ label: LocalizedStringKey, _ value: KeyPath<EditorSelection, Value>,
        _ command: @escaping (Value) -> EditorCommand, @ViewBuilder choices: () -> Choices
    ) -> some View {
        Picker(selection: Binding(
            get: { model?.selection[keyPath: value] ?? EditorSelection()[keyPath: value] },
            set: { model?.format(command($0)) }
        )) {
            choices()
        } label: {
            Text(ui: label)
        }
        .disabled(model?.isWriting != true)
    }
}
