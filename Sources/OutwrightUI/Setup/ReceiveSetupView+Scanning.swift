// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// Bring my setup from another device, by scanning the code a sending device shows, and why a move failed.
extension ReceiveSetupView {
    /// The scanner for the code a sending device shows; what it reads goes to the model.
    func scanner(_ model: ReceiveSetupModel) -> some View {
        Form {
            Section {
                CodeScanner(offersFiles: SetupSection.offersFiles(keeping: app.modules.setupKeeping)) { text in
                    Task { await model.scan(text) }
                }
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .listRowInsets(EdgeInsets())
                .accessibilityIdentifier("receive.scanner")
            } header: {
                scannerSteps.textCase(nil)
            }
            Section {
                Button { Task { await model.start() } } label: { Text(ui: "Show a code instead") }
                    .accessibilityIdentifier("receive.showCode")
            }
            firstRunWays
        }
    }

    /// What to do on the other device, in the words of the build: adding a device, or moving to one.
    @ViewBuilder private var scannerSteps: some View {
        if keptInStep {
            Text(
                ui: """
                    1. On your other device, open Settings › Vault & Devices › Add another device.
                    2. Scan the code it shows here.
                    """)
        } else {
            Text(
                ui: """
                    1. Open Outwright on your other device.
                    2. In Settings › Devices, choose Move to another device.
                    3. Scan the code it shows here.
                    """)
        }
    }

    /// Why scanning a code did not bring a setup; `keptInStep`: the build keeps the setup in step, so
    /// the sending device's choice is Add another device.
    static func scanFailure(_ failure: ReceiveSetupModel.Failure, keptInStep: Bool) -> Text {
        switch failure {
        case .notACode:
            Text(ui: "That isn't a code for moving your setup. Scan the code on your other device.")
        case .receivesToo:
            if keptInStep {
                Text(ui: "That device is receiving, not sending. On it, choose Add another device.")
            } else {
                Text(ui: "That device is receiving, not sending. On it, choose Move to another device.")
            }
        case .newerCode:
            Text(ui: "That code is from a newer version of Outwright. Update Outwright on this device first.")
        case .olderCode:
            Text(ui: "The other device has an older version of Outwright. Update it, then try again.")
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

    static func title(_ failure: ReceiveSetupModel.Failure) -> Text {
        failure == .expired ? Text(ui: "The code has expired") : Text(ui: "Nothing was brought over")
    }

    /// Why the move ended; `added`: the other device was adding this one to what it keeps.
    static func failure(_ failure: ReceiveSetupModel.Failure, keptInStep: Bool, added: Bool) -> Text {
        switch failure {
        case .expired:
            Text(ui: "No device scanned it in time.")
        case .handshake:
            Text(ui: "This code can't be used any more. Show a new one.")
        case .spent:
            Text(ui: "A device connected but didn't finish connecting, so the code can't be used again.")
        case .newerVersion:
            Text(ui: "It was sent from a newer version of Outwright. Update Outwright on this device and try again.")
        case .stopped:
            Text(ui: "It was cancelled on the other device.")
        case .wrongCode:
            Text(ui: "The code didn't match. Show a new code and try again.")
        case .lost:
            Text(ui: "The connection was lost. Keep both devices near each other and try again.")
        case .stoppedWaiting:
            stoppedWaiting(added: added)
        case .cannotListen:
            Text(
                ui: """
                    Outwright can't reach the local network. If you are asked, allow it (Settings › Privacy & \
                    Security › Local Network).
                    """)
        case .notACode, .receivesToo, .newerCode, .olderCode, .notFound:
            scanFailure(failure, keptInStep: keptInStep)
        }
    }

    /// The other device's wait for the choice ran out: as it said, nothing was added or brought here.
    private static func stoppedWaiting(added: Bool) -> Text {
        if added {
            Text(ui: "Your other device stopped waiting, so nothing was added. Try again, and choose within 5 minutes.")
        } else {
            Text(
                ui: """
                    Your other device stopped waiting, so nothing was brought here. Try again, and choose within 5 \
                    minutes.
                    """)
        }
    }
}
