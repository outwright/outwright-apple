// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Observation
public import SwiftUI

extension EnvironmentValues {
    /// A page opened from here opens as a sheet rather than pushed: on in the Mac's Settings window,
    /// where a pushed page's back button joins the window's toolbar in front of the tabs and the
    /// toolbar then marks the tab before the one in front. Off again inside such a sheet, whose own
    /// pages push as usual.
    @Entry public var opensPagesAsSheets = false
    /// The page sheets opened under a screen that opens a page of its own on request.
    @Entry public var pageSheets: PageSheets?
}

/// The page sheets open under a screen, so the screen can close them before it opens another: a
/// window shows one sheet at a time, and one asked for while another is up would never show.
@MainActor @Observable public final class PageSheets {
    /// Raised to ask every open page sheet to close.
    private(set) var closing = 0
    private var open = 0
    private var waiting: [@MainActor () -> Void] = []

    public init() {}

    /// Runs `then` once no page sheet is open, closing those that are first.
    public func closeAll(then: @escaping @MainActor () -> Void) {
        guard open > 0 else { return then() }
        waiting.append(then)
        closing &+= 1
    }

    func opened() { open += 1 }

    func closed() {
        open = max(0, open - 1)
        guard open == 0 else { return }
        let ready = waiting
        waiting = []
        for then in ready { then() }
    }
}

/// A row that opens a page: pushed, or a sheet with Done where `opensPagesAsSheets` is on.
public struct PageLink<Label: View, Destination: View>: View {
    private let destination: () -> Destination
    private let label: () -> Label
    @Environment(\.opensPagesAsSheets) private var asSheet
    @Environment(\.pageSheets) private var sheets
    @State private var isOpen = false

    public init(@ViewBuilder destination: @escaping () -> Destination, @ViewBuilder label: @escaping () -> Label) {
        self.destination = destination
        self.label = label
    }

    public var body: some View {
        if asSheet {
            Button { isOpen = true } label: { PageRow(label: label) }
                .buttonStyle(.plain)
                .onChange(of: isOpen) { _, now in if now { sheets?.opened() } }
                .onChange(of: sheets?.closing) { _, _ in isOpen = false }
                .closesForQuit($isOpen)
                .sheet(
                    isPresented: $isOpen, onDismiss: { sheets?.closed() },
                    content: { PageSheet(close: { isOpen = false }, content: destination) })
        } else {
            NavigationLink(destination: destination, label: label)
        }
    }
}

extension PageLink where Label == Text {
    /// A link whose label is a text of its own.
    public init(_ title: Text, @ViewBuilder destination: @escaping () -> Destination) {
        self.init(destination: destination) { title }
    }
}

extension View {
    /// Opens `destination` for `item` while it holds a value: pushed, or a sheet with Done where
    /// `opensPagesAsSheets` is on.
    public func pageDestination<Item: Hashable, Destination: View>(
        item: Binding<Item?>, @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        modifier(PageDestination(item: item, destination: destination))
    }

    /// The page closes its sheet itself, or holds it open, while `held`: the sheet's Done is not shown
    /// then (a restore under way, a page that asks before it is left).
    public func holdsPageSheet(_ held: Bool) -> some View {
        preference(key: PageSheetHeld.self, value: held)
    }
}

private struct PageSheetHeld: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// The item a page sheet is for, as a sheet's item.
private struct PresentedItem<Item: Hashable>: Identifiable {
    let id: Item
}

private struct PageDestination<Item: Hashable, Destination: View>: ViewModifier {
    @Binding var item: Item?
    let destination: (Item) -> Destination
    @Environment(\.opensPagesAsSheets) private var asSheet

    func body(content: Content) -> some View {
        if asSheet {
            content
                .closesForQuit($item)
                // By the item, so the page stays as it was while the sheet closes.
                .sheet(item: Binding(get: { item.map(PresentedItem.init) }, set: { item = $0?.id })) { shown in
                    PageSheet(close: { item = nil }, content: { destination(shown.id) })
                }
        } else {
            content.navigationDestination(item: $item, destination: destination)
        }
    }
}

/// A link's row where it opens a sheet: the label, and the mark a row that opens a page has.
private struct PageRow<Label: View>: View {
    let label: () -> Label

    var body: some View {
        HStack {
            label()
            Spacer(minLength: 8)
            Image(systemName: Icons.opensPage).font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}

/// A page opened as a sheet: on a stack of its own, where its pages push, with Done to close it
/// unless the page holds it.
private struct PageSheet<Content: View>: View {
    let close: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var held = false

    var body: some View {
        NavigationStack {
            content()
                .onPreferenceChange(PageSheetHeld.self) { held = $0 }
                .toolbar {
                    if !held {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(action: close) { Text(ui: "Done") }
                        }
                    }
                }
        }
        .environment(\.opensPagesAsSheets, false)
        .environment(\.pageSheets, nil)
        .sheetSize(.form)
    }
}
