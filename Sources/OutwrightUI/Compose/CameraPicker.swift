// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

#if canImport(UIKit)
import UIKit

/// A photo taken, handed to the encoding task; a UIImage is immutable once made.
private struct CameraShot: @unchecked Sendable {
    let image: UIImage
}

/// The system camera, for a photo to attach: what it takes comes back as JPEG (quality 0.85).
struct CameraPicker: UIViewControllerRepresentable {
    let taken: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    /// Whether this phone has a camera to offer (a simulator has none), asked on the main actor as
    /// UIKit is.
    nonisolated static func probe() async -> Bool {
        await MainActor.run { UIImagePickerController.isSourceTypeAvailable(.camera) }
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(taken: taken, close: { dismiss() })
    }

    @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let taken: (Data) -> Void
        let close: () -> Void

        init(taken: @escaping (Data) -> Void, close: @escaping () -> Void) {
            self.taken = taken
            self.close = close
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            close()
            guard let image = info[.originalImage] as? UIImage else { return }
            // A full-size photo's JPEG takes long enough to hitch the sheet's close: it is made away
            // from the main actor and handed back when ready.
            let shot = CameraShot(image: image)
            let taken = self.taken
            Task {
                let jpeg = await Task.detached(priority: .userInitiated) {
                    shot.image.jpegData(compressionQuality: 0.85)
                }.value
                if let jpeg { taken(jpeg) }
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            close()
        }
    }
}
#elseif os(macOS)
/// The Mac's camera.
struct CameraPicker: View {
    let taken: (Data) -> Void

    nonisolated static func probe() async -> Bool { MacCameraPicker.isAvailable }

    var body: some View { MacCameraPicker(taken: taken) }
}
#else
/// No camera where there is no UIKit or AppKit.
struct CameraPicker: View {
    let taken: (Data) -> Void

    nonisolated static func probe() async -> Bool { false }

    var body: some View { EmptyView() }
}
#endif
