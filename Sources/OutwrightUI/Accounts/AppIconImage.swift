// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI

/// The app's own icon as the build carries it; nothing where there is none.
public struct AppIconImage: View {
    private let size: CGFloat

    public init(size: CGFloat) { self.size = size }

    public var body: some View {
        if let icon = Self.icon {
            icon
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    private static let icon: Image? = {
        #if os(iOS)
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let name = (primary?["CFBundleIconFiles"] as? [String])?.last
        return name.flatMap { UIImage(named: $0) }.map { Image(uiImage: $0) }
        #else
        return NSApplication.shared.applicationIconImage.map { Image(nsImage: $0) }
        #endif
    }()
}
