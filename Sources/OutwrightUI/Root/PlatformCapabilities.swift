// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// What the platform the shared screens run on has: a screen offers a feature only where it is
/// here, and the model entry points of a feature that is not return without touching the engine.
public struct PlatformCapabilities: Sendable, Equatable {
    /// A camera to take a photo to attach.
    public var camera: Bool
    /// A camera to read the QR code of a move to another device.
    public var codeScanner: Bool
    /// An earlier version's data to hand to the engine (`HandoverModel`).
    public var handover: Bool
    /// APNs: the device token and the renewal of push (`NotificationsModel`).
    public var pushRegistration: Bool
    /// The engine takes its default signature from the app (`DefaultSignature`): the phone's, in its
    /// process. The Mac's daemon has a default of its own, the Mac's, which the app leaves alone.
    public var tellsDefaultSignature: Bool
    /// Compose and messages open in windows of their own, as many as the owner opens (the Mac);
    /// elsewhere compose is a sheet, one at a time, and a message opens in the list's place.
    public var windows: Bool
    /// The engine is a daemon the app reaches (the Mac): one that went is reached again at once, a few
    /// times, while the app runs. The phone's engine is its own, reached again on its return to the front.
    public var reachesDaemon: Bool
    /// The app claims new Inbox mail and posts its notices itself (the phone). On the Mac the daemon
    /// does, so they come with the app closed.
    public var announcesNewMail: Bool

    public init(
        camera: Bool, codeScanner: Bool, handover: Bool, pushRegistration: Bool,
        tellsDefaultSignature: Bool = true, windows: Bool = false, reachesDaemon: Bool = false,
        announcesNewMail: Bool = true
    ) {
        self.camera = camera
        self.codeScanner = codeScanner
        self.handover = handover
        self.pushRegistration = pushRegistration
        self.tellsDefaultSignature = tellsDefaultSignature
        self.windows = windows
        self.reachesDaemon = reachesDaemon
        self.announcesNewMail = announcesNewMail
    }

    /// The phone has all of it.
    public static let phone = PlatformCapabilities(
        camera: true, codeScanner: true, handover: true, pushRegistration: true)

    /// The Mac has a camera for a photo to attach, but no scanner: a move between a Mac and a phone has the
    /// phone scan and the Mac show the code. It has none of the rest. Its daemon keeps its own default
    /// signature.
    /// Compose and messages open in windows. A daemon that went is reached again while the app stays
    /// in front. The daemon announces new mail itself.
    public static let mac = PlatformCapabilities(
        camera: true, codeScanner: false, handover: false, pushRegistration: false,
        tellsDefaultSignature: false, windows: true, reachesDaemon: true, announcesNewMail: false)
}
