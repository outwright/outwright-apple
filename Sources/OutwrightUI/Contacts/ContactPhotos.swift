// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import CoreGraphics
import Foundation
import ImageIO
import OutwrightClient

/// A contact's picture read once from the engine (`contacts.photo`) and kept by the app by contact
/// until the contact changes, cut down once to the size it is drawn at.
@MainActor
enum ContactPhotos {
    private final class Box {
        let image: CGImage?
        /// The picture it was cut from.
        let data: Data
        init(_ image: CGImage?, data: Data) {
            self.image = image
            self.data = data
        }
    }

    private static let cache = NSCache<NSString, Box>()
    /// The most pictures an app holds at once; past it those read longest ago make room.
    private static let held = 500

    /// The contact's picture, read from the engine the first time (`fetch`: the card opened, so a
    /// server keeping photos apart is asked first); nil for none, or while the engine can't be read.
    static func photo(_ id: String, app: AppModel, fetch: Bool = false, held: Int = ContactPhotos.held) async -> Data? {
        if !fetch, let known = app.contactPhotos[id] {
            touch(id, app: app)
            return known.isEmpty ? nil : known
        }
        guard let read = await app.onEngine({ client throws(ClientError) in
            try await client.contactPhoto(id, fetch: fetch)
        }) else { return nil }
        if app.contactPhotos.count >= held {
            let dropped = app.contactPhotoOrder.prefix(held / 4)
            for old in dropped { app.contactPhotos[old] = nil }
            app.contactPhotoOrder.removeFirst(dropped.count)
        }
        app.contactPhotos[id] = read ?? Data()
        touch(id, app: app)
        return read
    }

    /// The contact's picture was read now: it is the last to make room.
    private static func touch(_ id: String, app: AppModel) {
        if app.contactPhotoOrder.last == id { return }
        app.contactPhotoOrder.removeAll { $0 == id }
        app.contactPhotoOrder.append(id)
    }

    /// The picture at `pixels` on its longer side, or nil when there is none or it can't be read.
    static func image(for id: String, data: Data?, pixels: Int) -> CGImage? {
        guard let data, !data.isEmpty else { return nil }
        // Keyed by contact and size, the picture compared on a hit: the same bytes held by the app
        // compare at once, where hashing them read every byte at every draw.
        let key = "\(id)-\(pixels)" as NSString
        if let hit = cache.object(forKey: key), hit.data == data { return hit.image }
        let image = thumbnail(data, pixels: pixels)
        cache.setObject(Box(image, data: data), forKey: key)
        return image
    }

    /// Nil too for a picture with a side past `maxSide`: it is never decoded.
    static func thumbnail(_ data: Data, pixels: Int, maxSide: Int = ContactPhotos.maxSide) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let data = safe(data, maxSide: maxSide),
            let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary)
        else { return nil }
        let thumbnail: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(pixels, 1_024))
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary)
    }
}

extension ContactPhotos {
    /// Pixels on either side of a contact's picture, at most: one claiming more (a decompression
    /// bomb) is never decoded, here or by the iPhone's Contacts.
    nonisolated static let maxSide = 8_000

    /// `data` when it reads as an image no larger than `maxSide` either way, else nil. Only the
    /// header is read.
    nonisolated static func safe(_ data: Data?, maxSide: Int = ContactPhotos.maxSide) -> Data? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let data, !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, options),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            (1...maxSide).contains(width), (1...maxSide).contains(height)
        else { return nil }
        return data
    }

    /// The longer side of a picture given to a contact, at most.
    nonisolated static let writtenSide = 512

    /// A picked picture as a contact keeps it: at most `writtenSide` pixels on its longer side, as
    /// a JPEG; nil when it can't be read.
    nonisolated static func prepared(_ data: Data) -> Data? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary),
            CGImageSourceGetCount(source) > 0
        else { return nil }
        let thumbnail: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: writtenSide
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary) else {
            return nil
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
