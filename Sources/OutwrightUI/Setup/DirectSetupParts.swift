// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

#if canImport(UIKit)
    import UIKit
#endif

/// A device by the name it gave, or by the screens' own word when it gave none.
enum SetupDevice {
    static func name(_ device: String) -> String {
        device.isEmpty ? L10n.string("your other device") : device
    }
}

/// A button of the bottom bar, as wide as the bar: the prominent one is the screen's main action.
struct SetupActionButton: View {
    let title: Text
    var prominent = true
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        if prominent {
            button.buttonStyle(.borderedProminent)
        } else {
            button.buttonStyle(.bordered)
        }
    }

    private var button: some View {
        Button(role: role, action: action) {
            title.frame(maxWidth: .infinity)
        }
    }
}

/// A step under way: a spinner, and what it is doing.
struct SetupWorking: View {
    let text: Text?

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            if let text {
                text.foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// The screen's buttons in a bar at the bottom, always in view, with only the content above scrolling.
    func setupActions(@ViewBuilder _ actions: () -> some View) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) { actions() }
                .controlSize(.large)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)
        }
    }

    /// Keeps the screen on while this view shows, as before once it goes.
    func keepsDeviceAwake() -> some View {
        modifier(KeepsDeviceAwake())
    }
}

private struct KeepsDeviceAwake: ViewModifier {
    @State private var before: Bool?

    func body(content: Content) -> some View {
        #if canImport(UIKit)
            content
                .onAppear {
                    before = UIApplication.shared.isIdleTimerDisabled
                    UIApplication.shared.isIdleTimerDisabled = true
                }
                .onDisappear {
                    UIApplication.shared.isIdleTimerDisabled = before ?? false
                    before = nil
                }
        #else
            content
        #endif
    }
}

/// The confirmation code the other device shows, typed here: six digits, then Continue.
struct ConfirmationCodeEntry: View {
    let typed: (String) -> Void
    @State private var code = ""
    @FocusState private var focused: Bool

    private var digits: String { code.filter(\.isNumber) }

    var body: some View {
        Form {
            Section {
                TextField(text: $code) { Text(verbatim: "000000") }
                    .font(.system(.title, design: .monospaced))
                    #if os(iOS)
                    .textContentType(.oneTimeCode)
                    .keyboardType(.numberPad)
                    #endif
                    .focused($focused)
                    .onSubmit { if digits.count == 6 { typed(digits) } }
                    .accessibilityIdentifier("receive.confirmationCode")
            } header: {
                Text(ui: "Enter the code shown on your other device").textCase(nil)
            }
        }
        .setupActions {
            SetupActionButton(title: Text(ui: "Continue")) { typed(digits) }
                .disabled(digits.count != 6)
                .accessibilityIdentifier("receive.continue")
        }
        .onAppear { focused = true }
    }
}
