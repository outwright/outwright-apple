// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
    import SwiftUI
    @preconcurrency import AVFoundation
    import AppKit

    /// The Mac's camera (or a Continuity Camera), for a photo to attach: what it takes comes back as JPEG
    /// (quality 0.85), as the phone's `CameraPicker` hands it back. The owner is asked for the camera the
    /// first time; nothing of a frame is kept after the photo is taken.
    struct MacCameraPicker: View {
        let taken: (Data) -> Void
        @State private var access: CameraAccess = .checking
        @State private var camera = MacCamera()
        @State private var shutter = PhotoShutter()
        @Environment(\.dismiss) private var dismiss
        @Environment(\.openURL) private var openURL

        private static let cameraSettings = "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"

        /// Whether this Mac has a camera to offer: it looks through the capture devices, so it is asked
        /// off the main actor (`CameraPresence`).
        nonisolated static var isAvailable: Bool { AVCaptureDevice.default(for: .video) != nil }

        var body: some View {
            Group {
                switch access {
                case .checking:
                    Color.black
                case .allowed:
                    VStack(spacing: 12) {
                        CameraPreview(camera: camera)
                        if shutter.phase == .failed {
                            Text(ui: "The photo couldn't be taken. Try again.")
                                .foregroundStyle(Theme.delete)
                                .accessibilityIdentifier("camera.failed")
                        }
                        HStack {
                            Button { close() } label: { Text(ui: "Cancel") }
                                .keyboardShortcut(.cancelAction)
                                .accessibilityIdentifier("camera.cancel")
                            Button { shoot() } label: { Text(ui: "Take photo") }
                                .keyboardShortcut(.defaultAction)
                                .accessibilityIdentifier("camera.shoot")
                        }
                        .padding(.bottom, 12)
                    }
                case .failed:
                    unavailable(
                        title: Text(ui: "The camera couldn't be started"),
                        text: Text(ui: "Try again later."))
                case .refused:
                    unavailable(
                        title: Text(ui: "Outwright can't use the camera"),
                        text: Text(ui: "Allow it in System Settings, under Privacy & Security, to take a photo."),
                        settings: true)
                case .absent:
                    unavailable(
                        title: Text(ui: "No camera"), text: Text(ui: "This Mac has no camera to take a photo with."))
                }
            }
            .frame(minWidth: 480, minHeight: 400)
            .task {
                access = await CameraAccess.ask()
                if access == .allowed, !camera.start() { access = .failed }
            }
            .onDisappear { camera.stop() }
        }

        private func unavailable(title: Text, text: Text, settings: Bool = false) -> some View {
            ContentUnavailableView {
                Label { title } icon: { Image(systemName: Icons.camera) }
            } description: {
                text
            } actions: {
                if settings {
                    Button {
                        if let url = URL(string: Self.cameraSettings) { openURL(url) }
                    } label: { Text(ui: "Open System Settings") }
                        .accessibilityIdentifier("camera.openSettings")
                }
                Button { close() } label: { Text(ui: "Cancel") }
            }
        }

        private func shoot() {
            guard shutter.press() else { return }
            let taken = taken
            camera.capture { jpeg in
                switch shutter.finished(photo: jpeg != nil) {
                case .deliver:
                    if let jpeg { taken(jpeg) }
                    close()
                case .fail:
                    break
                }
            }
        }

        private func close() {
            camera.stop()
            dismiss()
        }
    }

    /// The camera's picture.
    private struct CameraPreview: NSViewRepresentable {
        let camera: MacCamera

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.wantsLayer = true
            let layer = AVCaptureVideoPreviewLayer(session: camera.session)
            layer.videoGravity = .resizeAspect
            layer.frame = view.bounds
            layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            view.layer?.addSublayer(layer)
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {}
    }

    /// A capture session with one photo output. A frame lives only until the photo is encoded.
    @MainActor final class MacCamera {
        let session = AVCaptureSession()
        private let output = AVCapturePhotoOutput()
        private var holder: PhotoHolder?
        private var isConfigured = false

        /// Sets the session up (once) and starts it; false when the camera can't be used.
        func start() -> Bool {
            if isConfigured {
                run()
                return true
            }
            guard let device = AVCaptureDevice.default(for: .video),
                let input = try? AVCaptureDeviceInput(device: device)
            else { return false }
            session.beginConfiguration()
            session.sessionPreset = .photo
            let fits = session.canAddInput(input) && session.canAddOutput(output)
            if fits {
                session.addInput(input)
                session.addOutput(output)
            }
            session.commitConfiguration()
            guard fits else { return false }
            isConfigured = true
            // The saved photo is as the camera saw it, not mirrored as the preview of a front camera is.
            if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            run()
            return true
        }

        private func run() {
            let session = session
            DispatchQueue.global(qos: .userInitiated).async { if !session.isRunning { session.startRunning() } }
        }

        func stop() {
            let session = session
            DispatchQueue.global(qos: .userInitiated).async { if session.isRunning { session.stopRunning() } }
        }

        /// Takes one photo; `done` gets its JPEG, or nil when it could not be taken.
        func capture(done: @escaping @MainActor (Data?) -> Void) {
            let holder = PhotoHolder { [weak self] data in
                self?.holder = nil
                done(data)
            }
            self.holder = holder
            output.capturePhoto(with: AVCapturePhotoSettings(), delegate: holder)
        }
    }

    /// Receives the photo, encodes it as JPEG and lets go of it.
    private final class PhotoHolder: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
        private let done: @MainActor (Data?) -> Void

        init(done: @escaping @MainActor (Data?) -> Void) {
            self.done = done
        }

        func photoOutput(
            _ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: (any Error)?
        ) {
            let jpeg = error == nil ? photo.fileDataRepresentation().flatMap(Self.jpeg) : nil
            let done = done
            Task { @MainActor in done(jpeg) }
        }

        /// The photo's data as JPEG at quality 0.85.
        static func jpeg(_ data: Data) -> Data? {
            NSBitmapImageRep(data: data)?.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        }
    }
#endif
