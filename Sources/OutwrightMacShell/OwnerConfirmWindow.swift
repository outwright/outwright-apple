// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import OutwrightUI
public import SwiftUI

/// The daemon's confirm (an agent's send, delete or account change) in a panel of its own
/// (`ConfirmFront`): what it would do and its report, and a button per answer it offers (Allow, for an
/// agent's send or delete also Allow for 10 minutes and Always allow, and Deny). Deny is the default button, so
/// Return never allows; closing the panel or quitting is a no. Not a sheet, so it never holds up Quit.
struct OwnerConfirmView: View {
    let confirms: OwnerConfirms

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let question = confirms.current {
                Text(verbatim: question.text).font(.headline).fixedSize(horizontal: false, vertical: true)
                if !question.report.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(question.report.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    Spacer()
                    ForEach(question.choices, id: \.self) { choice in
                        if choice == .deny {
                            Button { confirms.answer(choice) } label: { Self.label(choice) }
                                .keyboardShortcut(.defaultAction)
                        } else {
                            Button { confirms.answer(choice) } label: { Self.label(choice) }
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 520, alignment: .leading)
        .onChange(of: confirms.current?.id, initial: true) { _, _ in
            ConfirmFront.shared.settled(confirms)
        }
        // Quit answers every confirm no (AppModel.closeSheetsForQuit) and the panel goes with it.
        .closesForQuit { ConfirmFront.shared.settled(confirms) }
    }

    private static func label(_ choice: OwnerConfirms.Choice) -> Text {
        switch choice {
        case .allow: Text(mac: "Allow")
        case .allowForAWhile: Text(mac: "Allow for 10 minutes")
        case .alwaysAllow: Text(mac: "Always allow")
        case .deny: Text(mac: "Deny")
        }
    }
}

/// Connects the confirms to the panel from whichever window of the app last appeared, so a confirm
/// is shown even when every other window is closed; every window carries it.
public struct OwnerConfirmOpener: ViewModifier {
    let confirms: OwnerConfirms?

    public init(confirms: OwnerConfirms?) {
        self.confirms = confirms
    }

    public func body(content: Content) -> some View {
        content.onAppear {
            guard let confirms else { return }
            Self.connect(confirms) { ConfirmFront.shared.show(confirms) }
        }
    }

    /// From now on each confirm shown is shown with `show`, and one shown already is shown now.
    @MainActor
    static func connect(_ confirms: OwnerConfirms?, show: @escaping @MainActor () -> Void) {
        guard let confirms else { return }
        confirms.onShow = show
        if confirms.current != nil { show() }
    }
}
