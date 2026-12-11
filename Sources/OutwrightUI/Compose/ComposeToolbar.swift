// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The glass capsule over the keyboard: attach (a file, photos, the camera), formatting, and More
/// (encrypt and sign). Formatting swaps the row for bold, italic, underline, lists and a link.
struct ComposeToolbar: View {
    let model: ComposeModel
    /// Opens where the account is set up to encrypt; nil when the build has nothing to set up.
    var setUp: (() -> Void)?
    /// Whether the platform has a camera to offer.
    let cameraOffered: Bool
    @ScaledMetric(relativeTo: .title3) private var tapWidth: CGFloat = 52
    @ScaledMetric(relativeTo: .title3) private var tapHeight: CGFloat = 44
    @ScaledMetric(relativeTo: .title3) private var barHeight: CGFloat = 52
    @State private var isFormatting = false
    @State private var isImporting = false
    @State private var isPickingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    /// Photos was chosen once: from then on the picker stands ready.
    @State private var photosAsked = false
    @State private var isShooting = false
    @State private var isAskingLink = false
    @State private var linkText = ""
    @State private var link = ""
    @State private var linkRejected = false
    @State private var failures: ComposeModel.AttachFailures?
    /// Whether the device has a camera: asked once as compose opens, not as the toolbar is drawn.
    @State private var camera = CameraPresence()

    /// Whether the bar is made: a moment after compose shows, so its window (or sheet) opens with
    /// the fields and the text drawn first; its room is kept meanwhile, so nothing moves.
    @State private var made = false

    var body: some View {
        if made {
            bar
        } else {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: barHeight)
                .task { made = true }
        }
    }

    private var bar: some View {
        HStack(spacing: 0) {
            if isFormatting {
                formatRow
            } else {
                mainRow
            }
        }
        .font(.title3)
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .frame(height: barHeight)
        .glassEffect(.regular.interactive(), in: .capsule)
        .frame(maxWidth: .infinity, alignment: .leading)
        // What of a forwarded or answered message didn't fit is said as compose opens.
        .onAppear { show(model.takeLeftOut()) }
        // What a paste, a drop or a picture fetched in the text could not add is said as it happens.
        .onChange(of: model.editorFailures) { _, failed in if !failed.isEmpty { show(model.takeEditorFailures()) } }
        .task { if cameraOffered { await camera.check() } }
        // Quit closes every picker, cover and alert of the toolbar.
        .closesForQuit {
            (isImporting, isPickingPhotos, isShooting, isAskingLink, linkRejected) = (false, false, false, false, false)
            failures = nil
        }
        .fileImporter(
            isPresented: $isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result else { return }
            Task { show(await model.attachFiles(urls)) }
        }
        // The photo library is opened only once Photos is chosen: the picker's modifier opens it
        // where it stands, which waits on the system's photo service (a third of a second).
        .modifier(PhotosWhenAsked(asked: photosAsked, isPresented: $isPickingPhotos, selection: $photos))
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            Task { await attachPhotos(items) }
        }
        .screenCover(isPresented: $isShooting) {
            CameraPicker { jpeg in show(failed(model.attachShot(jpeg, at: Date()))) }
                .ignoresSafeArea()
        }
        .alert(Text(ui: "Add a link"), isPresented: $isAskingLink) {
            if !hasSelection {
                TextField(text: $linkText) { Text(ui: "Text to show") }
            }
            TextField(text: $link) { Text(verbatim: "https://") }
                .urlEntry()
            Button { applyLink() } label: { Text(ui: "Add") }
            Button(role: .cancel) {} label: { Text(ui: "Cancel") }
        }
        .alert(Text(ui: "That isn't a web or email address"), isPresented: $linkRejected) {
            Button { linkRejected = false } label: { Text(ui: "OK") }
        } message: {
            Text(ui: "Type an address like example.org or name@example.org.")
        }
        // The counts are read from the presented value, so they hold while the alert closes.
        .alert(
            Text(ui: "Not everything was added"), isPresented: Binding(presenting: $failures), presenting: failures
        ) { _ in
            Button { failures = nil } label: { Text(ui: "OK") }
        } message: { failed in
            Text(verbatim: Self.explanation(failed))
        }
    }

    private var mainRow: some View {
        HStack(spacing: 0) {
            Menu {
                Button { isImporting = true } label: { ModuleLabel("Files", systemImage: Icons.document) }
                Button {
                    // The first time, the picker opens once its modifier is in place.
                    if photosAsked { isPickingPhotos = true } else { photosAsked = true }
                } label: {
                    ModuleLabel("Photos", systemImage: Icons.picture)
                }
                if cameraOffered, camera.isAvailable {
                    Button { isShooting = true } label: { ModuleLabel("Camera", systemImage: Icons.camera) }
                }
            } label: {
                Image(systemName: Icons.attachment)
                    .frame(width: tapWidth, height: tapHeight)
            }
            .accessibilityLabel(Text(ui: "Attach file"))
            button("Format", Icons.format) { withAnimation(.snappy) { isFormatting = true } }
            if let state = model.protection {
                more(state)
            }
        }
    }

    /// Encrypt and Sign (encrypting signs too, so Sign is ticked and fixed while Encrypt is on, unless
    /// the protection lets the owner sign separately); an account that can't protect offers to be set up
    /// instead.
    private func more(_ state: ComposeProtection) -> some View {
        Menu {
            if !state.canProtect, let setUp {
                Button(action: setUp) {
                    ModuleLabel("Set up encryption…", systemImage: Icons.locked)
                }
            } else {
                Toggle(isOn: Binding(get: { state.lockOn }, set: { _ in model.toggleLock() })) {
                    Label { Text(ui: "Encrypt") } icon: { Image(systemName: Icons.locked) }
                }
                .disabled(!state.canProtect || !state.canEncrypt)
                let signFixed = state.lockOn && !state.signsSeparately
                Toggle(isOn: Binding(get: { signFixed || state.signOn }, set: { _ in model.toggleSign() })) {
                    Label { Text(ui: "Sign") } icon: { Image(systemName: Icons.signed) }
                }
                .disabled(signFixed || !state.canProtect)
            }
        } label: {
            Image(systemName: Icons.more)
                .frame(width: tapWidth, height: tapHeight)
        }
        .accessibilityLabel(Text(ui: "More"))
        .accessibilityIdentifier("compose.lock")
    }

    private var formatRow: some View {
        HStack(spacing: 0) {
            // Seven buttons: a little narrower than the main row's, so the row fits a phone.
            let width = tapWidth * 0.84
            button("Back", Icons.back, width: width) { withAnimation(.snappy) { isFormatting = false } }
            format("Bold", Icons.bold, .bold, width: width)
            format("Italic", Icons.italic, .italic, width: width)
            format("Underline", Icons.underline, .underline, width: width)
            format("Bulleted list", Icons.bulletList, .bulletList, width: width)
            format("Numbered list", Icons.numberedList, .numberedList, width: width)
            button("Link", Icons.link, width: width, isOn: model.selection.link != nil) {
                linkText = ""
                link = ""
                isAskingLink = true
            }
        }
    }

    private func button(
        _ label: LocalizedStringKey, _ symbol: String, width: CGFloat? = nil, isOn: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundStyle(isOn ? Theme.accent : Color.primary)
                .frame(width: width ?? tapWidth, height: tapHeight)
                .background(isOn ? Theme.accentSoft : Color.clear, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(ui: label))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// A formatting button: applied to the selection, shown on where the selection has it.
    private func format(
        _ label: LocalizedStringKey, _ symbol: String, _ command: EditorCommand, width: CGFloat
    ) -> some View {
        button(label, symbol, width: width, isOn: Self.isOn(command, in: model.selection)) { model.format(command) }
    }

    // MARK: - Formatting

    /// Whether the selection has what the button applies.
    static func isOn(_ command: EditorCommand, in selection: EditorSelection) -> Bool {
        switch command {
        case .bold: selection.bold
        case .italic: selection.italic
        case .underline: selection.underline
        case .bulletList: selection.list == .bullet
        case .numberedList: selection.list == .numbered
        case .link: selection.link != nil
        }
    }

    /// Text is selected: the link goes on it. Else the link's text is asked for too.
    private var hasSelection: Bool { model.selection.hasRange }

    private func applyLink() {
        if !model.addLink(link, text: linkText) { linkRejected = true }
    }

    /// A web or mail address as typed ("example.org" is taken as https); nil when it is neither.
    static func linkURL(_ typed: String) -> URL? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasScheme = trimmed.contains("://") || trimmed.lowercased().hasPrefix("mailto:")
        let withScheme = hasScheme ? trimmed : "https://" + trimmed
        guard let url = URL(string: withScheme), let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "http", "https": return (url.host ?? "").contains(".") ? url : nil
        case "mailto":
            let address = RecipientParser.address(from: String(withScheme.dropFirst("mailto:".count)))
            return address == nil ? nil : url
        default: return nil
        }
    }

    // MARK: - Attaching

    /// Attaches the photos and videos picked, then says at once what wasn't added.
    private func attachPhotos(_ items: [PhotosPickerItem]) async {
        var failed = ComposeModel.AttachFailures()
        for item in items {
            // A file, not its bytes: the size is checked before anything is read into memory.
            guard let picked = try? await item.loadTransferable(type: PickedPhoto.self) else {
                failed.count(.unreadable)
                continue
            }
            defer { try? FileManager.default.removeItem(at: picked.url) }
            let type = UTType(filenameExtension: picked.url.pathExtension) ?? item.supportedContentTypes.first
            failed.count(await model.attachPhoto(picked.url, type: type, at: Date()))
        }
        show(failed)
    }

    private func failed(_ problem: ComposeModel.AttachProblem?) -> ComposeModel.AttachFailures {
        var failed = ComposeModel.AttachFailures()
        failed.count(problem)
        return failed
    }

    private func show(_ failed: ComposeModel.AttachFailures) {
        if !failed.isEmpty { failures = failed }
    }
}

extension ComposeToolbar {
    /// One line for each reason files were not added.
    static func explanation(_ failed: ComposeModel.AttachFailures) -> String {
        var lines: [String] = []
        if failed.tooLarge > 0 {
            lines.append(String(localized: "\(failed.tooLarge) files were not added (too large)", bundle: .module))
        }
        if failed.unreadable > 0 {
            lines.append(String(localized: "\(failed.unreadable) files could not be read", bundle: .module))
        }
        if failed.pastTheLimit > 0 {
            let count = failed.pastTheLimit
            lines.append(
                String(localized: "\(count) files were left out: at most 20 are added at a time", bundle: .module))
        }
        return lines.joined(separator: "\n")
    }
}

/// The photo picker, put in place only once it is asked for.
private struct PhotosWhenAsked: ViewModifier {
    let asked: Bool
    @Binding var isPresented: Bool
    @Binding var selection: [PhotosPickerItem]

    func body(content: Content) -> some View {
        if asked {
            content
                .photosPicker(
                    isPresented: $isPresented, selection: $selection, maxSelectionCount: 10,
                    matching: .any(of: [.images, .videos]))
                // Asked for this time: it opens now that it stands ready.
                .task { isPresented = true }
        } else {
            content
        }
    }
}

/// A photo from the picker as a file of its own in the temporary folder, which the reader then
/// reads only as far as the room for attachments allows.
struct PickedPhoto: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image, importing: copy)
        FileRepresentation(importedContentType: .movie, importing: copy)
    }

    private static func copy(_ received: ReceivedTransferredFile) throws -> PickedPhoto {
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("photo-\(UUID().uuidString)")
            .appendingPathExtension(received.file.pathExtension)
        try FileManager.default.copyItem(at: received.file, to: copy)
        return PickedPhoto(url: copy)
    }
}
