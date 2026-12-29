// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI

extension EnvironmentValues {
    /// The settings window's navigator, where its pages open in place with ‹ and › (the Mac's
    /// Settings); nil where a page pushes on its navigation stack as usual (the phone).
    @Entry public var settingsNavigator: SettingsNavigator?
}

/// A row that opens a page: in place in the Mac's Settings window (`settingsNavigator`), pushed
/// everywhere else.
public struct PageLink<Label: View, Destination: View>: View {
    private let destination: () -> Destination
    private let label: () -> Label
    @Environment(\.settingsNavigator) private var navigator

    public init(@ViewBuilder destination: @escaping () -> Destination, @ViewBuilder label: @escaping () -> Label) {
        self.destination = destination
        self.label = label
    }

    public var body: some View {
        if let navigator {
            let destination = destination
            Button { navigator.open { AnyView(destination()) } } label: { PageRow(label: label) }
                .buttonStyle(.plain)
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
    /// Opens `destination` for `item` once it holds a value: in place in the Mac's Settings window
    /// (the item then taken, as the page is the navigator's), pushed everywhere else.
    public func pageDestination<Item: Hashable, Destination: View>(
        item: Binding<Item?>, @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        modifier(PageDestination(item: item, destination: destination))
    }

    /// The page can't be left while `held` (a restore under way): ‹ is greyed out in the Mac's
    /// Settings window; a pushed page hides its own back button.
    public func holdsPage(_ held: Bool) -> some View {
        modifier(PageHold(held: held))
    }
}

private struct PageDestination<Item: Hashable, Destination: View>: ViewModifier {
    @Binding var item: Item?
    let destination: (Item) -> Destination
    @Environment(\.settingsNavigator) private var navigator

    func body(content: Content) -> some View {
        if let navigator {
            content.onChange(of: item, initial: true) { _, asked in
                guard let asked else { return }
                item = nil
                let destination = destination
                navigator.open { AnyView(destination(asked)) }
            }
        } else {
            content.navigationDestination(item: $item, destination: destination)
        }
    }
}

private struct PageHold: ViewModifier {
    let held: Bool
    @Environment(\.settingsNavigator) private var navigator

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(held)
            .onChange(of: held, initial: true) { _, now in navigator?.held = now }
            .onDisappear { if held { navigator?.held = false } }
    }
}

/// A link's row where it opens a page in place: the label, and the mark a row that opens a page has.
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
