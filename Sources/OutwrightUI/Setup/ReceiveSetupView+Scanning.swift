// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// Bring my setup from another device, by scanning the code a sending device (a Mac) shows.
extension ReceiveSetupView {
    /// The scanner for the code a sending device shows; what it reads goes to the model.
    func scanner(_ model: ReceiveSetupModel) -> some View {
        Form {
            Section {
                CodeScanner { text in
                    Task { await model.scan(text) }
                }
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .listRowInsets(EdgeInsets())
                .accessibilityIdentifier("receive.scanner")
            } header: {
                Text(
                    ui: """
                        On your other device, open Outwright, choose Move to another device and scan the code it \
                        shows.
                        """)
                    .textCase(nil)
            }
            Section {
                Button { Task { await model.start() } } label: { Text(ui: "Show a code instead") }
                    .accessibilityIdentifier("receive.showCode")
            }
        }
    }

    /// Why scanning a code did not bring a setup.
    static func scanFailure(_ failure: ReceiveSetupModel.Failure) -> Text {
        switch failure {
        case .notACode:
            Text(ui: "That isn't a code for moving your setup. Scan the code on your other device.")
        case .receivesToo:
            Text(ui: "That device is receiving, not sending. On it, choose Move to another device.")
        case .newerCode:
            Text(ui: "That code is from a newer version of Outwright. Update Outwright on this device first.")
        case .notFound:
            Text(
                ui: """
                    The other device wasn't found. Keep both devices near each other, with Outwright open on the \
                    code. If you are asked, allow Outwright on the local network (Settings › Privacy & Security › \
                    Local Network).
                    """)
        default:
            Text(ui: "The connection was lost. Keep both devices near each other and try again.")
        }
    }
}
