// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import AuthenticationServices
@preconcurrency import Engine
import Foundation
import OutwrightClient
import UIKit

// MARK: - The sign-in sheet

/// A provider's sign-in page in the system's sign-in sheet. The engine listens on a loopback
/// redirect (RFC 8252), so the sheet is never the one to end the sign-in: the app closes it when
/// the sign-in command has answered (`finish`).
final class SignInBrowser: NSObject, AppBrowserProtocol, @unchecked Sendable {
    static let shared = SignInBrowser()
    private let lock = NSLock()
    private var session: ASWebAuthenticationSession?
    /// Where the open sheet is shown; held here, as the session holds it weakly.
    private var anchor: WindowAnchor?
    /// The owner closed the sheet (Cancel): the app cancels the sign-in, which would otherwise wait
    /// its five minutes for a redirect that will not come.
    var cancelled: (@Sendable () -> Void)?

    func open(_ url: String?) throws {
        guard let url, let address = URL(string: url) else { throw PlatformError(text: "not a web address") }
        DispatchQueue.main.async {
            // With no window on screen there is nowhere to show the sheet: the sign-in ends at once,
            // rather than waiting its five minutes for a redirect that cannot come.
            guard let anchor = WindowAnchor.current() else {
                self.cancelled?()
                return
            }
            // The callback never comes: the redirect goes to the engine's loopback listener. The
            // session ends only by the owner's Cancel, or by `finish`, which forgets it first.
            let never = ASWebAuthenticationSession.Callback.customScheme("outwright-never")
            let session = ASWebAuthenticationSession(url: address, callback: never) { _, error in
                guard (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin else { return }
                // Still held: the owner's Cancel, not `finish`'s.
                let byOwner = self.lock.withLock { () -> Bool in
                    defer {
                        self.session = nil
                        self.anchor = nil
                    }
                    return self.session != nil
                }
                if byOwner { self.cancelled?() }
            }
            session.presentationContextProvider = anchor
            // Not ephemeral: an owner already signed in with the provider in Safari is not asked again.
            session.prefersEphemeralWebBrowserSession = false
            self.lock.withLock {
                self.session = session
                self.anchor = anchor
            }
            _ = session.start()
        }
    }

    /// Closes the sheet once the sign-in has answered.
    func finish() {
        DispatchQueue.main.async {
            let session = self.lock.withLock { () -> ASWebAuthenticationSession? in
                defer {
                    self.session = nil
                    self.anchor = nil
                }
                return self.session
            }
            session?.cancel()
        }
    }

}

/// Where the sign-in sheet is shown: the app's key window, else a window on its scene in front.
@MainActor
final class WindowAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window: ASPresentationAnchor

    private init(window: ASPresentationAnchor) {
        self.window = window
    }

    /// The anchor of the window on screen now; nil when the app shows no scene.
    static func current() -> WindowAnchor? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let key = scenes.flatMap(\.windows).first(where: \.isKeyWindow) {
            return WindowAnchor(window: key)
        }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene.map { WindowAnchor(window: ASPresentationAnchor(windowScene: $0)) }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window
    }
}
