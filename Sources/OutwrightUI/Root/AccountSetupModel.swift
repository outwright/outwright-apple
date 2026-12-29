// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import Observation
public import OutwrightClient

/// Setting accounts up: the setup file and the direct move (the engine makes, reads and moves the
/// setup; the screens ask the owner), and signing in with a provider. `AppModel.setup`.
@Observable @MainActor
public final class AccountSetupModel: AppDomain {
    @ObservationIgnored weak var app: AppModel?
    /// A setup file opened from elsewhere: the one shown, and the one waiting for a sheet to close.
    var setupFileToOpen: SetupFileRequest?
    var pendingSetupFile: SetupFileRequest?
    /// Bring my setup from another device, opened from an empty screen. Shown from the root, so it stays
    /// while the empty screen goes as the accounts arrive.
    var isBringingSetup = false
    /// Settings' file picker for a setup file to restore, asked by a row of Settings or of a module's
    /// section; Settings presents it, so it outlives the row.
    var isPickingSetupFile = false
    /// The first run's Bring my setup is restoring or showing its report: a setup file opened meanwhile
    /// waits instead of closing the first run over it, and opens once the owner leaves it.
    public var firstRunHeld = false {
        didSet {
            if firstRunHeld { app?.usage.setupBegan() }
            guard oldValue, !firstRunHeld, let app, app.isAddingAccount, app.addingFirstAccount,
                pendingSetupFile != nil
            else { return }
            app.isAddingAccount = false
        }
    }
    /// A screen that sets something up (pairing, a restore, a vault's sheet) came or went.
    public func setupScreen(_ id: UUID, isOpen: Bool) {
        if isOpen {
            openSetupScreens.insert(id)
            app?.usage.setupBegan()
        } else {
            openSetupScreens.remove(id)
        }
    }
    /// The setup screens open now.
    private(set) var openSetupScreens: Set<UUID> = []
    /// The providers whose sign-in in the browser is under way.
    var signingInProviders: Set<String> = []
    /// The system's sign-in sheet, as the app shell reaches it; nil in a test.
    @ObservationIgnored public var signInSheet: SignInSheetControl?
    @ObservationIgnored var signInTask: Task<Result<EngineAccount, ClientError>, Never>?

    init() {}

    /// The model of a backup, a move or a restore, unlocking with the device's own lock; nil without
    /// an app.
    func setupModel() -> SetupModel? {
        guard let app else { return nil }
        let client = app.client
        let ask = app.push.support?.askPermission ?? app.push.notifyPermission
        let push = app.push
        let notices = SetupNotices(
            anyOn: { await NotificationsModel.anyNotificationsOn(client) }, ask: ask,
            pushUp: { [weak push] in await push?.renewPushForAccountsBroughtHere() })
        return SetupModel(
            client: client, unlock: SystemDeviceUnlock(), notices: notices, phoneContacts: phoneContactsForSetup())
    }

    /// The model of sending the setup straight to another device, unlocking with the device's own lock.
    func sendSetupModel() -> SendSetupModel? {
        guard let app else { return nil }
        return SendSetupModel(
            client: app.client, unlock: SystemDeviceUnlock(),
            addsDevice: { [weak app] in SendSetupView.adds(keeping: app?.modules.setupKeeping) },
            others: app.modules.setupKeeping?.asks,
            paired: { [weak app] outcome in
                app?.usage.signal(.devicePaired(
                    UsagePairing(side: .sent, outcome: outcome, kept: app?.modules.setupKeeping?.keepsSetup ?? false)))
            })
    }

    /// The model of receiving the setup straight from another device: brought here as a file is, and
    /// the accounts it added read and watched at once.
    func receiveSetupModel() -> ReceiveSetupModel? {
        guard let setup = setupModel() else { return nil }
        let keeper = app?.modules.setupKeeping
        return ReceiveSetupModel(
            setup: setup, restored: { [weak self] in await self?.restoredFromSetup() },
            arrived: { await keeper?.arrived() }, others: keeper?.asks,
            paired: { [weak app] pairing in app?.usage.signal(.devicePaired(pairing)) })
    }

    /// Restored accounts that came with saving their contacts to the phone on (the engine's report):
    /// the app keeps the switch on for them and asks for access, and refused, the switch goes off for
    /// them (as turning it on in the account's settings does).
    func phoneContactsForSetup() -> SetupPhoneContacts {
        let phoneExport = app?.phoneExport
        return SetupPhoneContacts(
            saving: { items in
                guard let phoneExport else { return [] }
                let accounts = items.filter { $0.kind == .account }
                await MainActor.run { for account in accounts { phoneExport.setSaves(true, account.label) } }
                return accounts
            },
            ask: { await phoneExport?.requestAccess() ?? false },
            turnOff: { items in
                guard let phoneExport else { return [] }
                await MainActor.run { for item in items { phoneExport.setSaves(false, item.label) } }
                return items
            })
    }

    /// A setup file was opened from elsewhere. It replaces the first-run screen, which closes for
    /// it; over another sheet it waits until that sheet is closed. Where a keeper is the only way to
    /// bring a setup, nothing is restored from it.
    public func openSetupFile(_ url: URL) {
        guard SetupSection.offersFiles(keeping: app?.modules.setupKeeping) else {
            SetupModel.discardHandedOver(url)
            return
        }
        let request = SetupFileRequest(url: url)
        // The newer file takes the place of one still waiting, whose handed-over copy goes.
        if let waiting = pendingSetupFile { SetupModel.discardHandedOver(waiting.url) }
        pendingSetupFile = nil
        if let app, app.isAddingAccount, app.addingFirstAccount, !firstRunHeld {
            pendingSetupFile = request
            app.isAddingAccount = false
        } else if let app, app.isPresenting || app.eventToShow != nil {
            pendingSetupFile = request
        } else {
            setupFileToOpen = request
        }
    }

    /// Removes the handed-over setup files no restore will open, keeping the one showing and the one
    /// waiting. Also when the app goes to the background, so a file left by an app closed before or
    /// during its restore does not linger.
    public func sweepSetupFiles(inbox: URL? = SetupModel.handedOverFolder) {
        let waiting = [setupFileToOpen, pendingSetupFile].compactMap { $0?.url }
        SetupModel.sweepHandedOver(inbox: inbox, keeping: waiting)
    }

    /// The restore sheet closed: what waited for it opens, and with still no account the first
    /// run opens as it would have at launch. Handed-over setup files no restore will open are swept
    /// then, keeping the ones still to be restored; `inbox` is where iOS puts them.
    func setupFileClosed(inbox: URL? = SetupModel.handedOverFolder) {
        app?.openPending()
        sweepSetupFiles(inbox: inbox)
        guard let app, setupFileToOpen == nil, pendingSetupFile == nil, !app.isAddingAccount else { return }
        if app.heldAccounts.isEmpty { app.isAddingAccount = true }
    }

    /// Accounts were restored from a setup: they show at once, as a new account does. Their
    /// notifications came with them.
    public func restoredFromSetup() async {
        await accountsArrived()
    }

    /// An account was just added: it shows at once (`accountsArrived`). Its notifications are
    /// switched on first, as the switch in its settings would: push where the engine offers it,
    /// local notices otherwise. A refused permission leaves them off.
    public func accountAdded(_ account: EngineAccount) async {
        guard let app else { return }
        await app.reloadEngineAccounts()
        await app.push.switchNotificationsOn(account)
        await accountsArrived()
    }

    /// Accounts came (added or restored): they show at once with their folders (the engine syncs
    /// and watches them from the moment they are kept), their Inboxes saying mail is on its way
    /// until their first sync ends; then everything is brought in step.
    func accountsArrived() async {
        guard let app else { return }
        await app.reloadEngineAccounts()
        await app.reloadEngineFolders()
        await app.refresh()
    }
}

/// A setup file to restore.
struct SetupFileRequest: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}
