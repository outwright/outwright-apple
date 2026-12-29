// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// The toolbar's format row, shown in place of its main row while formatting: the toggles as
/// buttons, the paragraph's style, the font, size, colour and alignment as menus showing the
/// selection's, scrolling sideways where it is wider than the bar.
struct ComposeFormatRow: View {
    let model: ComposeModel
    let tapWidth: CGFloat
    let tapHeight: CGFloat
    /// Back to the main row.
    let back: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                button("Back", Icons.back, action: back)
                format("Bold", Icons.bold, .bold)
                format("Italic", Icons.italic, .italic)
                format("Underline", Icons.underline, .underline)
                format("Strikethrough", Icons.strikethrough, .strikethrough)
                format("Bulleted list", Icons.bulletList, .bulletList)
                format("Numbered list", Icons.numberedList, .numberedList)
                format("Outdent", Icons.outdent, .outdent)
                    .disabled(!model.selection.indented)
                format("Indent", Icons.indent, .indent)
                styleMenu
                fontMenu
                sizeMenu
                colourMenu
                alignmentMenu
                button("Link", Icons.link, isOn: model.selection.link != nil) { model.askForLink() }
                format("Clear formatting", Icons.clearFormatting, .clearFormatting)
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .accessibilityIdentifier("compose.formatRow")
    }

    private var styleMenu: some View {
        menu("Style", Icons.textStyle) {
            Picker(selection: chosen(\.style, { .style($0 ?? .normal) })) {
                ForEach(TextStyle.allCases, id: \.self) { Text(ui: $0.label).tag(TextStyle?.some($0)) }
            } label: { EmptyView() }
        }
    }

    private var fontMenu: some View {
        menu("Font", Icons.font) {
            Picker(selection: chosen(\.font, { .font($0) })) {
                Text(ui: "Default").tag(EditorFont?.none)
                ForEach(EditorFont.allCases, id: \.self) { Text(verbatim: $0.name).tag(EditorFont?.some($0)) }
            } label: { EmptyView() }
        }
    }

    private var sizeMenu: some View {
        menu("Size", Icons.textSize) {
            Picker(selection: chosen(\.size, { .size($0) })) {
                ForEach(TextSize.allCases, id: \.self) { Text(ui: $0.label).tag($0) }
            } label: { EmptyView() }
        }
    }

    private var colourMenu: some View {
        Menu {
            Picker(selection: chosen(\.colour, { .colour($0) })) {
                Text(ui: "Automatic").tag(TextColour?.none)
                ForEach(TextColour.allCases, id: \.self) { colour in
                    Label {
                        Text(ui: colour.label)
                    } icon: {
                        Image(systemName: Icons.swatch).foregroundStyle(colour.color)
                    }
                    .tag(TextColour?.some(colour))
                }
            } label: { EmptyView() }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: model.selection.colour == nil ? Icons.textColour : Icons.swatch)
                .foregroundStyle(model.selection.colour?.color ?? Color.primary)
                .frame(width: tapWidth, height: tapHeight)
        }
        .accessibilityLabel(Text(ui: "Text colour"))
    }

    private var alignmentMenu: some View {
        menu("Alignment", model.selection.alignment.symbol) {
            Picker(selection: chosen(\.alignment, { .align($0) })) {
                ForEach(EditorAlignment.allCases, id: \.self) { alignment in
                    Label { Text(ui: alignment.label) } icon: { Image(systemName: alignment.symbol) }
                        .tag(alignment)
                }
            } label: { EmptyView() }
        }
    }

    /// A menu of the format row: its choices ticked on the selection's.
    private func menu<Content: View>(
        _ label: LocalizedStringKey, _ symbol: String, @ViewBuilder content: () -> Content
    ) -> some View {
        Menu {
            content().pickerStyle(.inline)
        } label: {
            Image(systemName: symbol)
                .foregroundStyle(Color.primary)
                .frame(width: tapWidth, height: tapHeight)
        }
        .accessibilityLabel(Text(ui: label))
    }

    /// The selection's value of a menu, applied to the editor when one is chosen.
    private func chosen<Value>(
        _ value: KeyPath<EditorSelection, Value>, _ command: @escaping (Value) -> EditorCommand
    ) -> Binding<Value> {
        Binding(get: { model.selection[keyPath: value] }, set: { model.format(command($0)) })
    }

    private func button(
        _ label: LocalizedStringKey, _ symbol: String, isOn: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundStyle(isOn ? Theme.accent : Color.primary)
                .frame(width: tapWidth, height: tapHeight)
                .background(isOn ? Theme.accentSoft : Color.clear, in: .capsule)
                // The whole capsule takes the tap, not only the glyph: a plain button's clear
                // background is no part of its hit area.
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(ui: label))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// A formatting button: applied to the selection, shown on where the selection has it.
    private func format(_ label: LocalizedStringKey, _ symbol: String, _ command: EditorCommand) -> some View {
        button(label, symbol, isOn: ComposeToolbar.isOn(command, in: model.selection)) { model.format(command) }
    }
}

// The format row's names and looks of the editor's formats.
extension TextStyle {
    var label: LocalizedStringKey {
        switch self {
        case .normal: "Normal text"
        case .heading1: "Heading 1"
        case .heading2: "Heading 2"
        case .heading3: "Heading 3"
        }
    }
}

extension TextSize {
    var label: LocalizedStringKey {
        switch self {
        case .small: "Small"
        case .normal: "Normal"
        case .large: "Large"
        case .huge: "Huge"
        }
    }
}

extension TextColour {
    var label: LocalizedStringKey {
        switch self {
        case .grey: "Grey"
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .purple: "Purple"
        case .pink: "Pink"
        }
    }

    var color: Color {
        let parts = components.map { Double(max(0, min(255, $0))) / 255 }
        guard parts.count == 3, let red = parts.first, let blue = parts.last else { return .primary }
        return Color(red: red, green: parts[1], blue: blue)
    }
}

extension EditorAlignment {
    var label: LocalizedStringKey {
        switch self {
        case .left: "Align left"
        case .centre: "Centre"
        case .right: "Align right"
        }
    }

    var symbol: String {
        switch self {
        case .left: Icons.alignLeft
        case .centre: Icons.alignCentre
        case .right: Icons.alignRight
        }
    }
}
