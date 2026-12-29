// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Move to another device: scan the code the other device shows, show the code typed there, confirm what
/// goes, unlock and send; or send the setup as a file instead. Add another device, with keeping on here:
/// the same, the code typed there the one confirmation, and the device stays in sync after. Leaving the
/// screen ends the transfer.
struct SendSetupView: View {
    let app: AppModel
    /// What the owner came to do: move the setup (Back up and move), or add a device (the keeper's pages).
    var purpose: Purpose = .move

    enum Purpose { case move, addDevice }

    /// The keeper that asks first: only adding a device, where the owner may have what it keeps.
    static func gate(_ purpose: Purpose, keeping: (any SetupKeeping)?) -> (any SetupKeeping)? {
        guard purpose == .addDevice, let keeping, keeping.available else { return nil }
        return keeping
    }

    /// The keeper's screen for a pairing the engine refused while adding a device.
    static func refusal(_ code: String?, _ purpose: Purpose, keeping: (any SetupKeeping)?) -> AnyView? {
        guard let code else { return nil }
        return gate(purpose, keeping: keeping)?.refusedPairing(code)
    }

    /// Whether sending adds the other device to what the keeper keeps here (keeping is on), or moves
    /// the setup there.
    static func adds(keeping: (any SetupKeeping)?) -> Bool {
        guard let keeping else { return false }
        return keeping.available && keeping.keepsSetup
    }

    /// Sending adds the other device to what is kept here; else it moves the setup.
    private var adds: Bool { Self.adds(keeping: app.modules.setupKeeping) }
    @State private var model: SendSetupModel?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if let model {
                // Adding a device, the keeper may ask first (keeping turned on); moving asks nothing.
                if let keeping = Self.gate(purpose, keeping: app.modules.setupKeeping) {
                    keeping.beforePairing(AnyView(content(model)))
                } else {
                    content(model)
                }
            } else {
                SetupWorking(text: nil)
            }
        }
        // Adding a device, as the owner came to do or as keeping on here makes it.
        .navigationTitle(
            adds || Self.gate(purpose, keeping: app.modules.setupKeeping) != nil
                ? Text(ui: "Add another device") : Text(ui: "Move to another device"))
        .inlineNavigationTitle()
        .keepsDeviceAwake()
        .countsAsSetup(app)
        .onAppear {
            guard model == nil, let model = app.setup.sendSetupModel() else { return }
            self.model = model
            // Moving, what goes is listed before a code is scanned.
            if !adds { Task { await model.loadItems() } }
        }
        // Sending as a file covers this screen too: the transfer ends then, and the scanner is back after.
        .onDisappear { model?.cancel() }
    }

    @ViewBuilder private func content(_ model: SendSetupModel) -> some View {
        switch model.state {
        // One branch for both, so the scanner (and its camera) stays the same view when a wrong code shows.
        case .scanning, .wrongCode:
            switch Self.way(for: app.capabilities) {
            case .scan:
                scanner(model, problem: Self.problem(of: model.state))
            case .showCode:
                SetupWorking(text: Text(ui: "Making a code…"))
                    .task { await model.showCode() }
            }
        case .showing(let code, let expires):
            showing(model, code: code, expires: expires)
        case .connecting(let device):
            SetupWorking(text: Text(ui: "Connecting to \(SetupDevice.name(device))…"))
        case .failed(let failure):
            if let screen = Self.refusal(model.refusal, purpose, keeping: app.modules.setupKeeping) {
                screen
            } else {
                failed(model, failure)
            }
        default:
            connected(model)
        }
    }

    /// The move once the devices are connected: the code, the confirmation (moving), sending, an approval,
    /// the end.
    @ViewBuilder private func connected(_ model: SendSetupModel) -> some View {
        switch model.state {
        case .confirmationCode(let code):
            confirmationCode(code)
        case .confirm(let device, let items):
            confirm(model, device: device, items: items)
        case .sending:
            SetupWorking(text: Text(ui: "Sending… Keep both devices near each other."))
        case .waitingForReceiver:
            SetupWorking(text: Text(ui: "Waiting for your other device…"))
        case .approving(let account, let page, let userCode):
            approving(account: account, page: page, userCode: userCode)
        case .sent(let device):
            sent(device)
        default:
            EmptyView()
        }
    }

    // MARK: The code shown

    /// How this device finds the other: it scans the code the other shows, or (a Mac has no scanner) it
    /// shows a code for the other device to scan.
    enum Way { case scan, showCode }

    static func way(for capabilities: PlatformCapabilities) -> Way {
        capabilities.codeScanner ? .scan : .showCode
    }

    private func showing(_ model: SendSetupModel, code: String, expires: Date) -> some View {
        Form {
            Section {
                QRCode(text: code)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 320)
                    .frame(maxWidth: .infinity)
                    .accessibilityElement()
                    .accessibilityLabel(Text(ui: "The code to scan"))
                    .accessibilityIdentifier("setup.code")
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = Int(expires.timeIntervalSince(context.date).rounded(.up))
                    if left > 0 {
                        Text(ui: "Valid for \(ReceiveSetupView.minutes(left))")
                            .foregroundStyle(Theme.secondaryText)
                            .monospacedDigit()
                    } else {
                        Button { model.scanAgain() } label: { Text(ui: "Show a new code") }
                            .accessibilityIdentifier("setup.newCode")
                    }
                }
            } header: {
                Text(
                    ui: """
                        1. Open Outwright on your other device.
                        2. Choose Bring my setup from another device.
                        3. Scan this code.
                        """)
                    .textCase(nil)
            } footer: {
                if adds {
                    Text(ui: "Keep both devices near each other.")
                } else {
                    Text(ui: "Keep both devices near each other. Nothing is sent until you confirm here.")
                }
            }
            moving(model)
        }
    }

    /// Moving, what goes is listed, and the setup may go as a file instead where no keeper is the way;
    /// adding a device neither.
    @ViewBuilder private func moving(_ model: SendSetupModel) -> some View {
        if !adds {
            SetupItemSections(items: model.items)
            if SetupSection.offersFiles(keeping: app.modules.setupKeeping) {
                Section {
                    NavigationLink {
                        ExportSetupView(app: app, purpose: .move)
                    } label: {
                        ModuleLabel("Send as a file instead", systemImage: Icons.sendAsFile)
                    }
                    .accessibilityIdentifier("setup.sendAsFile")
                }
            }
        }
    }

    // MARK: The scanner

    private func scanner(_ model: SendSetupModel, problem: SendSetupModel.Problem?) -> some View {
        Form {
            Section {
                CodeScanner(offersFiles: SetupSection.offersFiles(keeping: app.modules.setupKeeping)) { text in
                    Task { await model.scanned(text) }
                }
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .listRowInsets(EdgeInsets())
                    .accessibilityIdentifier("setup.scanner")
            } header: {
                Text(
                    ui: """
                        1. Open Outwright on your other device.
                        2. Choose Bring my setup from another device.
                        3. Scan the code it shows here.
                        """)
                    .textCase(nil)
            } footer: {
                // A scanned code and a pasted one are told wrong here, under the scanner.
                if let problem {
                    Self.problem(problem).foregroundStyle(Theme.delete)
                }
            }
            Section {
                Button {
                    let text = SetupClipboard().pasted()
                    Task { await model.pasted(text) }
                } label: {
                    ModuleLabel("Paste a code", systemImage: Icons.paste)
                }
                .accessibilityIdentifier("setup.pasteCode")
            } footer: {
                Text(ui: "Copied the code on your other device? Paste it here.")
            }
            moving(model)
        }
    }

    static func problem(of state: SendSetupModel.State) -> SendSetupModel.Problem? {
        if case .wrongCode(let problem) = state { problem } else { nil }
    }

    static func problem(_ problem: SendSetupModel.Problem) -> Text {
        switch problem {
        case .notACode:
            Text(ui: "That isn't a code for moving your setup. Scan the code on your other device.")
        case .sendsToo:
            Text(ui: "That device is sending, not receiving. On it, choose Bring my setup from another device.")
        case .newerVersion:
            Text(ui: "That code is from a newer version of Outwright. Update Outwright on this device first.")
        case .olderVersion:
            Text(ui: "The other device has an older version of Outwright. Update it, then try again.")
        }
    }

    // MARK: Confirming

    /// The code the owner types on the other device before anything is asked here.
    private func confirmationCode(_ code: String) -> some View {
        Form {
            Section {
                Text(verbatim: code)
                    .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                    .kerning(6)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("setup.confirmationCode")
            } header: {
                Text(ui: "Type this code on your other device").textCase(nil)
            }
        }
    }

    /// Moving: what goes, to the device by the name it gave, sent once the owner confirms and unlocks.
    private func confirm(_ model: SendSetupModel, device: String, items: [SetupItem]) -> some View {
        Form {
            Section {
                Text(ui: "Send your setup to \(SetupDevice.name(device))?")
                    .font(.headline)
            } footer: {
                Text(ui: "What is listed below goes to that device only, encrypted. You unlock first.")
            }
            SetupItemSections(items: items)
        }
        .setupActions {
            SetupActionButton(title: Text(ui: "Send")) {
                Task { await model.send() }
            }
            .accessibilityIdentifier("setup.send")
            SetupActionButton(title: Text(ui: "Cancel"), prominent: false, role: .cancel) {
                model.cancel()
            }
            .accessibilityIdentifier("setup.cancelSend")
        }
    }

    /// The other device's sign-in to an account, approved here: the code to type on the page, which
    /// opens only when the owner asks.
    private func approving(account: String, page: URL, userCode: String) -> some View {
        Form {
            Section {
                if !userCode.isEmpty {
                    Text(verbatim: userCode)
                        .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                        .kerning(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("setup.userCode")
                }
            } header: {
                if userCode.isEmpty {
                    Text(ui: "Open the page and approve the sign-in for \(account).").textCase(nil)
                } else {
                    Text(
                        ui: """
                            Open the page and approve the sign-in for \(account). If it asks for a code, enter \
                            this one.
                            """)
                        .textCase(nil)
                }
            }
        }
        .setupActions {
            SetupActionButton(title: Text(ui: "Open page")) { openURL(page) }
                .accessibilityIdentifier("setup.openPage")
        }
    }

    // MARK: The end

    private func sent(_ device: String) -> some View {
        ContentUnavailableView {
            Label {
                // With keeping on here, the device is added and stays in sync.
                if adds {
                    Text(ui: "\(SetupDevice.name(device)) is added")
                } else {
                    Text(ui: "Your setup is on \(SetupDevice.name(device))")
                }
            } icon: {
                Image(systemName: Icons.succeeded)
            }
        } description: {
            if adds {
                Text(ui: "Your accounts and settings now stay in sync on both.")
            } else {
                Text(ui: "Its report shows on that device.")
            }
        }
        .setupActions {
            SetupActionButton(title: Text(ui: "Done")) { dismiss() }
                .accessibilityIdentifier("setup.done")
        }
    }

    private func failed(_ model: SendSetupModel, _ failure: SendSetupModel.Failure) -> some View {
        ContentUnavailableView {
            Label { Text(ui: "Not sent") } icon: { Image(systemName: Icons.warning) }
        } description: {
            Self.failure(failure)
        } actions: {
            if failure != .cannotBeMade {
                Button { model.scanAgain() } label: {
                    if Self.way(for: app.capabilities) == .showCode {
                        Text(ui: "Show a new code")
                    } else {
                        Text(ui: "Scan again")
                    }
                }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("setup.scanAgain")
            }
        }
    }

    static func failure(_ failure: SendSetupModel.Failure) -> Text {
        switch failure {
        case .notFound:
            Text(
                ui: """
                    The other device wasn't found. Keep both devices near each other, with Outwright open on the \
                    code. If you are asked, allow Outwright on the local network (Settings › Privacy & Security › \
                    Local Network).
                    """)
        case .handshake:
            Text(ui: "The other device doesn't hold this code any more. Show a new code on it and scan that.")
        case .stopped:
            Text(ui: "It was cancelled on the other device.")
        case .lost, .timedOut:
            Text(ui: "The connection was lost. Keep both devices near each other and try again.")
        case .cannotBeMade:
            Text(ui: "Your setup can't be sent: something in it is too large, or damaged.")
        case .unavailable:
            Text(ui: "Your setup couldn't be read on this device just now. Try again.")
        case .expired:
            Text(ui: "No device scanned the code in time.")
        case .wrongCode:
            Text(ui: "The code didn't match. Show a new code and try again.")
        case .cannotListen:
            Text(
                ui: """
                    Outwright can't reach the local network. If you are asked, allow it (Settings › Privacy & \
                    Security › Local Network).
                    """)
        }
    }
}
