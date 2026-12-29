// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import OutwrightClient
public import SwiftUI

/// A line a module shows at the top of Settings, over every page of it, while it has something to
/// say; it shows nothing otherwise.
@MainActor public protocol SettingsBanner: AnyObject {
    func banner() -> AnyView
}

/// What keeps the owner's setup in step between devices. Where the owner may have it, it is the only
/// way to back up or bring a setup: no setup file and no plain move is offered.
@MainActor public protocol SetupKeeping: AnyObject {
    /// This device's setup is kept in step (keeping is on here): the keeper's section shows it with
    /// adding a device, and sending to a device adds it.
    var keepsSetup: Bool { get }
    /// The owner may have the setup kept in step on this device (the build leaves it free, or the owner
    /// has Plus). Where not, nothing speaks of it: sending to a device moves the setup, as without a
    /// keeper.
    var available: Bool { get }
    /// What the screen adding a device shows in place of the pairing (`pairing`), where the keeper is
    /// available: it may ask its own question first, then show it. Moving to another device asks none.
    func beforePairing(_ pairing: AnyView) -> AnyView
    /// After a pairing that brought this device into the keeper's setup: whether it is in; nil when
    /// that could not be told.
    func arrived() async -> Bool?
    /// The keeper's screen in place of a pairing adding a device that the engine refused with `code`
    /// (a limit of the keeper's, say); nil: the pairing's own failure shows.
    func refusedPairing(_ code: String) -> AnyView?
    /// What the keeper says before the owner confirms what a device adding this one brings; nil:
    /// nothing.
    func beforeBringing() -> AnyView?
    /// Answers the keeper's own asks the engine puts while two devices pair (adding one asks the
    /// owner's presence); nil: it has none.
    var asks: EngineClient.AskHandler? { get }
}

extension SetupKeeping {
    public func beforePairing(_ pairing: AnyView) -> AnyView { pairing }
    public func arrived() async -> Bool? { nil }
    public func refusedPairing(_ code: String) -> AnyView? { nil }
    public func beforeBringing() -> AnyView? { nil }
    public var asks: EngineClient.AskHandler? { nil }
}

/// What brings the owner's setup back at the first run with nothing asked, before Add account opens.
@MainActor public protocol FirstRunRestore: AnyObject {
    /// Brings the setup here when there is one to bring; whether it did. False soon when there is none.
    func restore() async -> Bool
    /// What the first run shows while it brings the setup (`restored` false), and once it has.
    func screen(restored: Bool) -> AnyView
    /// What the first run's welcome says above the address, such as that this device was removed; nil: nothing.
    func firstRunNotice() -> AnyView?
    /// The way back for an owner with none of their other devices, offered under Add this device on the
    /// first run; nil: none.
    func firstRunWithoutDevice() -> FirstRunWayBack?
}

extension FirstRunRestore {
    public func firstRunNotice() -> AnyView? { nil }
    public func firstRunWithoutDevice() -> FirstRunWayBack? { nil }
}

/// A row and the page it opens.
public struct FirstRunWayBack {
    public let title: String
    public let page: @MainActor () -> AnyView

    public init(title: String, page: @escaping @MainActor () -> AnyView) {
        self.title = title
        self.page = page
    }
}

/// How far the modules' restore at the first run has got.
public enum FirstRunRestorePhase: Sendable, Equatable {
    case restoring
    /// The setup came back; its screen stays until the owner closes it.
    case restored
}

/// What a module says about removing an account from this device.
@MainActor public protocol AccountRemovalNotes: AnyObject {
    /// nil: nothing to say.
    func removal(of account: EngineAccount) async -> AccountRemovalNote?
    /// Answers the module's own asks the engine puts while an account is removed; nil: it has none.
    var asks: EngineClient.AskHandler? { get }
}

extension AccountRemovalNotes {
    public var asks: EngineClient.AskHandler? { nil }
}

/// A module's word on removing an account: a line the confirmation adds, or a refusal with a way out.
public enum AccountRemovalNote {
    case note(String)
    case refused(AccountRemovalRefusal)
}

/// The account can't be removed here as things are: why, and the page that puts it right.
public struct AccountRemovalRefusal: Identifiable {
    public let id = UUID()
    public let title: String
    public let message: String
    /// The button that opens `choice`.
    public let action: String
    public let choice: @MainActor () -> AnyView

    public init(title: String, message: String, action: String, choice: @escaping @MainActor () -> AnyView) {
        self.title = title
        self.message = message
        self.action = action
        self.choice = choice
    }
}

extension SettingsModel {
    /// What the modules say about removing the account, in their order.
    public func removalNotes(of account: EngineAccount) async -> [AccountRemovalNote] {
        guard let app else { return [] }
        var notes: [AccountRemovalNote] = []
        for module in app.modules.removalNotes {
            if let note = await module.removal(of: account) { notes.append(note) }
        }
        return notes
    }

    /// Answers the modules' asks while an account is removed; nil: none has any, so the app's own
    /// answers stand.
    var removalAsks: EngineClient.AskHandler? {
        let handlers = app?.modules.removalNotes.compactMap(\.asks) ?? []
        guard !handlers.isEmpty else { return nil }
        return { ask in
            for handler in handlers {
                if let answer = await handler(ask) { return answer }
            }
            return nil
        }
    }
}

/// The screens a module may open for the setup's own ways to and from another device or a file.
public enum SetupScreens {
    /// Move to another device: this device's setup sent straight to another.
    @MainActor public static func sendToAnotherDevice(_ app: AppModel) -> some View {
        SendSetupView(app: app, purpose: .move)
    }

    /// Add another device: as moving, the keeper asking first where the owner may have what it keeps
    /// (keeping turned on), and the device kept in step after while it is on.
    @MainActor public static func addAnotherDevice(_ app: AppModel) -> some View {
        SendSetupView(app: app, purpose: .addDevice)
    }

    /// Bring my setup from another device: a code for a device that has the setup to scan.
    @MainActor public static func bringFromAnotherDevice(_ app: AppModel) -> some View {
        ReceiveSetupView(app: app)
    }

    /// Add account that returns to the page that opened it once the account is in.
    @MainActor public static func addAccountAndReturn(_ app: AppModel) -> some View {
        AddAccountView(app: app, placement: .pushed, returnsOnAdd: true)
    }

    /// A text as a QR code, drawn sharp at any size.
    @MainActor public static func qrCode(_ text: String) -> some View {
        QRCode(text: text).aspectRatio(1, contentMode: .fit)
    }

    /// The same code as a shape, for a page that keeps it sharp at any size (a printed one).
    @MainActor public static func qrShape(_ text: String) -> some Shape {
        QRCodeShape(modules: QRCode.modules(text))
    }

    /// The camera reading QR codes: each text it reads goes to `found`. A keeper's alone, so its
    /// messages name no setup file.
    @MainActor public static func codeScanner(found: @escaping (String) -> Void) -> some View {
        CodeScanner(offersFiles: false, found: found).aspectRatio(1, contentMode: .fit)
    }
}
