// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import AVFoundation

/// Whether the camera can be used, asked for when it hasn't been yet: what the phone's code scanner
/// and the Mac's photo camera show for it.
enum CameraAccess: Equatable {
    case checking, allowed, refused, absent
    /// There is a camera, but it could not be set up.
    case failed

    /// What the system's answer means before the owner is asked: nil while the owner has not been asked.
    static func known(hasCamera: Bool, status: AVAuthorizationStatus) -> CameraAccess? {
        guard hasCamera else { return .absent }
        switch status {
        case .authorized: return .allowed
        case .notDetermined: return nil
        default: return .refused
        }
    }

    /// The camera's access now, the owner asked the first time.
    static func ask() async -> CameraAccess {
        let hasCamera = AVCaptureDevice.default(for: .video) != nil
        if let known = known(hasCamera: hasCamera, status: AVCaptureDevice.authorizationStatus(for: .video)) {
            return known
        }
        return await AVCaptureDevice.requestAccess(for: .video) ? .allowed : .refused
    }
}

/// The shutter of a photo camera: one photo in flight at a time, and a photo that did not come is a failure
/// the owner sees, never a silent close.
struct PhotoShutter: Equatable {
    enum Phase: Equatable { case idle, capturing, failed }
    enum Outcome: Equatable { case deliver, fail }

    private(set) var phase: Phase = .idle

    /// The owner pressed the button: whether a photo is to be taken now.
    mutating func press() -> Bool {
        guard phase != .capturing else { return false }
        phase = .capturing
        return true
    }

    /// The photo came (or did not): whether it is handed over or a failure shows.
    mutating func finished(photo: Bool) -> Outcome {
        phase = photo ? .idle : .failed
        return photo ? .deliver : .fail
    }
}
