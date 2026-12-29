// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
public import SwiftUI
import OutwrightClient

/// The Mac's Settings window (⌘,), as the Mac's System Settings is: the parts (`SettingsPart`) down a
/// sidebar, the chosen part's page beside it, and every further page opening in place of the one
/// before, with ‹ and › at the top (`SettingsNavigator`); built from the same screens the phone's
/// Settings has. Its sheets close when the app quits, and closing the window leaves nothing waiting.
public struct MacSettingsView: View {
    let app: AppModel
    @State private var tab: SettingsPart = .general
    /// The extra address of an account whose page was asked for, until it opens.
    @State private var address: String?
    /// The window has shown: its page is made now.
    @State private var shown = false
    @State private var host = SettingsPartHost()
    @State private var navigator = SettingsNavigator()

    public init(app: AppModel) {
        self.app = app
    }

    public var body: some View {
        let layout = SettingsLayout(sections: app.modules.settingsSections, platform: .mac)
        NavigationSplitView {
            let chosen = Binding<SettingsPart?>(get: { tab }, set: { if let part = $0 { choose(part) } })
            List(layout.parts, id: \.self, selection: chosen) { part in
                Label { Text(ui: part.title(keeps: keeps)) } icon: {
                    Image(systemName: part.icon(keeps: keeps))
                }
                    .tag(part)
                    .accessibilityIdentifier("settings.part.\(part)")
            }
            // A page that can't be left (a restore under way) holds the window to it.
            .disabled(navigator.held)
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            if shown {
                NavigationStack(path: navigator.path) {
                    page(tab)
                        .navigationTitle(Text(ui: tab.title(keeps: keeps)))
                        .modifier(SettingsPageChrome(navigator: navigator))
                        .navigationDestination(for: UUID.self) { id in
                            // ‹ is the window's, as in System Settings; each page has the same form and bar.
                            navigator.page(id)
                                .navigationBarBackButtonHidden(true)
                                .modifier(SettingsPageChrome(navigator: navigator))
                        }
                }
                .safeAreaInset(edge: .top, spacing: 0) { SettingsBanners(app: app) }
            }
        }
        .environment(\.settingsNavigator, navigator)
        .frame(minWidth: 790, idealWidth: 890, minHeight: 500, idealHeight: 620)
        .sheetRoom()
        .settingsPartHost($host, app: app)
        .task {
            shown = true
            PerfMarks.shown(.sheet, content: UUID())
        }
        .environment(app)
        // An account's settings asked for (a banner, the sidebar's account menu): its page opens.
        .onChange(of: app.settingsWindowRequests, initial: true) { _, _ in
            // A page that can't be left (a restore under way) keeps the window; the ask waits for it.
            guard !navigator.held, let asked = app.takeSettingsPlace() else { return }
            choose(.accounts)
            guard app.heldAccounts.contains(where: { $0.id == asked.account }) else { return }
            address = asked.address
            navigator.open { [app, $address] in
                AnyView(LiveAccountPage(app: app, id: asked.account, opening: $address))
            }
        }
    }

    /// The build keeps the setup in step: Devices takes the keeper's name.
    private var keeps: Bool { app.modules.setupKeeping != nil }

    /// Another part chosen: its own page, afresh.
    private func choose(_ part: SettingsPart) {
        tab = part
        navigator.reset()
    }

    @ViewBuilder private func page(_ part: SettingsPart) -> some View {
        let layout = SettingsLayout(sections: app.modules.settingsSections, platform: .mac)
        if part == .accounts {
            MacAccountsSettings(app: app, host: $host)
        } else {
            Form {
                SettingsPartView(app: app, part: part, layout: layout, platform: .mac, host: $host)
            }
        }
    }
}

/// What every page of the Settings window has, the first and each opened on it: the grouped form,
/// and ‹ and › at the top.
private struct SettingsPageChrome: ViewModifier {
    let navigator: SettingsNavigator

    func body(content: Content) -> some View {
        content
            .formStyle(.grouped)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button { navigator.back() } label: { Image(systemName: "chevron.left") }
                        .disabled(!navigator.canGoBack)
                        .accessibilityLabel(Text(ui: "Back"))
                        .keyboardShortcut("[", modifiers: .command)
                    Button { navigator.forward() } label: { Image(systemName: "chevron.right") }
                        .disabled(!navigator.canGoForward)
                        .accessibilityLabel(Text(ui: "Forward"))
                        .keyboardShortcut("]", modifiers: .command)
                }
            }
    }
}
#endif
