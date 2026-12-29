// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Bring my setup from another device: a code for the other device to scan, then what it sends, with a
/// switch per account, the button, a question for each thing that differs here, and the report. Leaving the screen
/// ends the transfer; once the restore has begun, only Done leaves it.
struct ReceiveSetupView: View {
    let app: AppModel
    /// On the first run, Done closes the first run when accounts came.
    var closesFirstRun = false
    /// Opened as a sheet of its own (from an empty screen): Cancel closes it until the restore begins.
    var cancellable = false
    @State private var model: ReceiveSetupModel?
    /// The code is hidden whenever the app is not in front, so the app switcher's snapshot never holds it.
    @Environment(\.scenePhase) private var scenePhase
    /// Whether the app went to the background while the code showed: iOS may have ended its listening meanwhile.
    @State private var wentToBackground = false
    /// The code last copied: "Copied" shows while it is the code on screen, a new code shows Copy again.
    @State private var copiedCode: String?
    /// The code shown as text, asked for with Can't scan the code?: a new code is shown as a picture again.
    @State private var codeAsText: String?
    /// The module's way back for an owner with no other device, opened on the first run.
    @State private var wayBack: Bool?
    @Environment(\.dismiss) private var dismiss
    /// Whether this device can scan a sending device's code.
    private var canScan: Bool { app.capabilities.codeScanner }
    /// The owner may have the setup kept on this device (`SetupKeeping.available`), so the other device's way
    /// is Add another device; else it is Move to another device, and nothing speaks of keeping it.
    var keptInStep: Bool { app.modules.setupKeeping?.available ?? false }

    var body: some View {
        Group {
            if let model {
                content(model)
            } else {
                SetupWorking(text: nil)
            }
        }
        .navigationTitle(keptInStep ? Text(ui: "Add this device") : Text(ui: "Bring here"))
        .inlineNavigationTitle()
        .navigationBarBackButtonHidden(isRestoring)
        .interactiveDismissDisabled(isRestoring)
        .holdsPage(isRestoring)
        .toolbar { toolbar }
        .keepsDeviceAwake()
        .countsAsSetup(app)
        .setupQuestion(model?.setup)
        // Held by the screen, not the row: the screen's content goes while the page is over it.
        .pageDestination(item: $wayBack) { _ in
            app.modules.firstRunRestore?.firstRunWithoutDevice()?.page()
        }
        .onAppear {
            guard model == nil, let model = app.setup.receiveSetupModel() else { return }
            self.model = model
            Task { await model.open(canScan: canScan) }
        }
        // iOS may end the listening while the app is in the background: back in front, a code still shown is
        // replaced by a new one.
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: wentToBackground = true
            case .active where wentToBackground:
                wentToBackground = false
                if let model { Task { await model.cameBackFromBackground() } }
            default: break
            }
        }
        // The session ends with the screen; coming back makes a new model and a new code. A restore under way
        // keeps its model (it can't be left, and only Done closes it).
        // On the first run, a restore under way or its report holds the first run open for a setup file.
        .onChange(of: isRestoring) { _, now in if closesFirstRun { app.setup.firstRunHeld = now } }
        .onDisappear {
            // Only what it held itself: the way back's page holds the first run by its own word.
            if closesFirstRun, isRestoring { app.setup.firstRunHeld = false }
            guard model?.state != .restoring, model?.state != .approving else { return }
            model?.cancel()
            model = nil
        }
    }

    /// The restore has begun: it can't be left halfway, and its report closes with Done.
    private var isRestoring: Bool {
        switch model?.state {
        case .restoring?, .approving?, .report?: true
        default: false
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if cancellable, !isRestoring {
            ToolbarItem(placement: .cancellationAction) {
                Button { dismiss() } label: { Text(ui: "Cancel") }
                    .accessibilityIdentifier("receive.cancel")
            }
        }
    }

    private func done(_ report: SetupReport) {
        if closesFirstRun, report.added.contains(where: { $0.kind == .account }) {
            app.isAddingAccount = false
        } else {
            dismiss()
        }
    }

    @ViewBuilder private func content(_ model: ReceiveSetupModel) -> some View {
        switch model.state {
        case .starting:
            SetupWorking(text: Text(ui: "Making a code…"))
        case .scanningCode:
            scanner(model)
        case .connecting(let device):
            SetupWorking(text: Text(ui: "Connecting to \(SetupDevice.name(device))…"))
        case .showing(let code, let expires):
            showing(model, code: code, expires: expires)
        case .typingCode, .waiting, .choosing, .restoring, .approving:
            connected(model)
        case .report(let report):
            SetupReportForm(
                report: report, source: .device(model.origin), note: keptNote(model), lead: joinedLine(model))
                .setupActions {
                    SetupActionButton(title: Text(ui: "Done")) { done(report) }
                        .accessibilityIdentifier("receive.done")
                }
        case .failed(let failure):
            failed(model, failure)
        }
    }

    /// The move once the devices are connected: the code typed, the owner confirming there, what comes,
    /// bringing it here, an approval there.
    @ViewBuilder private func connected(_ model: ReceiveSetupModel) -> some View {
        switch model.state {
        case .typingCode:
            ConfirmationCodeEntry { model.typed($0) }
        case .waiting:
            SetupWorking(text: Text(ui: "Connected. Confirm on your other device."))
        case .choosing(let preview):
            choosing(model, preview)
        case .restoring:
            SetupWorking(text: Text(ui: "Bringing here…"))
        case .approving:
            SetupWorking(text: Text(ui: "Approve the sign-in on your other device."))
        default:
            EmptyView()
        }
    }

    // MARK: The code

    /// The code as text, for a device that takes it typed or pasted (the Mac's `outwright setup
    /// send --code`): selectable, and copied until the code expires, Universal Clipboard taking it
    /// to the Mac.
    @ViewBuilder
    private func codeText(_ code: String, expires: Date) -> some View {
        Text(verbatim: code)
            .font(.footnote.monospaced())
            .textSelection(.enabled)
            .accessibilityIdentifier("receive.codeText")
        Button {
            SetupClipboard().copyExpiring(code, until: expires)
            copiedCode = code
        } label: {
            if copiedCode == code {
                ModuleLabel("Copied", systemImage: Icons.confirm)
            } else {
                ModuleLabel("Copy code", systemImage: Icons.copy)
            }
        }
        .accessibilityIdentifier("receive.copyCode")
    }

    /// The code as text for a device that can't scan it, behind Can't scan the code?, with what to do with it.
    @ViewBuilder
    private func codeAsTextSection(_ code: String, expires: Date) -> some View {
        if codeAsText == code {
            Section {
                codeText(code, expires: expires)
            } footer: {
                Text(
                    ui: """
                        Copy the code, then choose Paste a code on your other device. The copy reaches it when \
                        both are signed in to the same Apple Account.
                        """)
            }
        } else {
            Section {
                Button { codeAsText = code } label: {
                    ModuleLabel("Can't scan the code?", systemImage: Icons.help)
                }
                .accessibilityIdentifier("receive.cantScan")
            }
        }
    }

    private func showing(_ model: ReceiveSetupModel, code: String, expires: Date) -> some View {
        Form {
            Section {
                Group {
                    if scenePhase == .active {
                        QRCode(text: code)
                    } else {
                        Image(systemName: Icons.codeHidden)
                            .font(.largeTitle)
                            .foregroundStyle(Theme.secondaryText)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 320)
                .frame(maxWidth: .infinity)
                .accessibilityElement()
                .accessibilityLabel(Text(ui: "The code to scan"))
                .accessibilityIdentifier("receive.code")
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    remaining(until: expires, now: context.date)
                }
            } header: {
                showingSteps.textCase(nil)
            } footer: {
                Text(ui: "Keep both devices near each other. Nothing is sent until you confirm on the other device.")
            }
            if scenePhase == .active {
                codeAsTextSection(code, expires: expires)
            }
            if canScan {
                Section {
                    Button { model.beginScanning() } label: {
                        ModuleLabel("Scan the other device's code instead", systemImage: Icons.camera)
                    }
                    .accessibilityIdentifier("receive.scanInstead")
                }
            }
            firstRunWays
        }
    }

    /// On the first run, the ways in without the other device: the module's way back, and a setup file
    /// where the build restores one.
    @ViewBuilder var firstRunWays: some View {
        if closesFirstRun {
            if let way = app.modules.firstRunRestore?.firstRunWithoutDevice() {
                Section {
                    Button { wayBack = true } label: { Text(verbatim: way.title) }
                        .accessibilityIdentifier("addAccount.bringBackVault")
                }
            }
            if SetupSection.offersFiles(keeping: app.modules.setupKeeping) {
                FirstRunRestoreSection(app: app)
            }
        }
    }

    /// What to do on the other device, in the words of the build: adding a device, or moving to one.
    @ViewBuilder private var showingSteps: some View {
        if keptInStep {
            Text(
                ui: """
                    1. On your other device, open Settings › Vault & Devices › Add another device.
                    2. Scan this code.
                    """)
        } else {
            Text(
                ui: """
                    1. Open Outwright on your other device.
                    2. In Settings › Devices, choose Move to another device.
                    3. Scan this code.
                    """)
        }
    }

    /// The time left, and a new code once it has run out.
    @ViewBuilder private func remaining(until expires: Date, now: Date) -> some View {
        let left = max(0, Int(expires.timeIntervalSince(now).rounded(.up)))
        if left > 0 {
            Text(ui: "Valid for \(Self.minutes(left))")
                .foregroundStyle(Theme.secondaryText)
                .monospacedDigit()
                .accessibilityIdentifier("receive.expiry")
        } else {
            newCodeButton
        }
    }

    /// Seconds as minutes and seconds, 4:05.
    static func minutes(_ seconds: Int) -> String {
        let (minutes, rest) = seconds.quotientAndRemainder(dividingBy: 60)
        return rest < 10 ? "\(minutes):0\(rest)" : "\(minutes):\(rest)"
    }

    private var newCodeButton: some View {
        Button {
            Task { await model?.newCode() }
        } label: {
            Text(ui: "Show a new code")
        }
        .accessibilityIdentifier("receive.newCode")
    }

    /// What the report says first when the account the setup is kept on did not come: this device
    /// is not in step.
    private func keptNote(_ model: ReceiveSetupModel) -> Text? {
        model.keptAccountMissing
            ? Text(
                ui: "This device isn't kept in sync: your main account didn't come across. Add this device again.")
            : nil
    }

    /// What the report says first when the pairing made this device one of those kept in sync.
    private func joinedLine(_ model: ReceiveSetupModel) -> Text? {
        model.joined ? Text(uiNamingDevice: "This iPhone now stays in sync with your other devices.") : nil
    }

    // MARK: What differs

    /// What comes, with a switch per account, while the other device waits for the answer; after the button,
    /// each thing that differs here is asked in turn.
    private func choosing(_ model: ReceiveSetupModel, _ preview: SetupPreview) -> some View {
        Form {
            if model.addsDevice, let warning = app.modules.setupKeeping?.beforeBringing() { warning }
            SetupItemSections(items: preview.items, choosing: model.setup)
        }
        .setupActions {
            // As the other device says: adding this one, or moving its setup here.
            Group {
                if model.addsDevice {
                    Text(
                        ui: """
                            What you already have on this device stays as it is; if something differs, you're asked \
                            about it.
                            """)
                } else {
                    Text(
                        ui: """
                            What you already have on this device stays as it is; if something differs, you're asked \
                            about it. Your other device waits up to 5 minutes. If it stops waiting, nothing is brought \
                            here.
                            """)
                }
            }
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
            SetupActionButton(title: model.addsDevice ? Text(ui: "Add device") : Text(ui: "Bring here")) {
                Task { await model.restoreChosen() }
            }
            .accessibilityIdentifier("receive.restore")
        }
    }

    // MARK: The end

    private func failed(_ model: ReceiveSetupModel, _ failure: ReceiveSetupModel.Failure) -> some View {
        ContentUnavailableView {
            Label { Self.title(failure) } icon: { Image(systemName: Icons.warning) }
        } description: {
            Self.failure(failure, keptInStep: keptInStep, added: model.addsDevice)
        } actions: {
            // Back where the owner came from: the scanner after a scanned code, else a new code.
            if model.failedScanning {
                Button { model.scanAgain() } label: { Text(ui: "Scan again") }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("receive.scanAgain")
            } else {
                newCodeButton.buttonStyle(.borderedProminent)
            }
        }
    }
}
