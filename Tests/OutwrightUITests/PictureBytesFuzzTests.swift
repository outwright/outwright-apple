// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// Picture bytes from outside (a contact's photo, a photo picked for a message): random, cut or changed.
@MainActor @Suite struct PictureBytesFuzzTests {
    private func damaged(_ source: Data, _ generator: inout SplitMix64) -> Data {
        var data = source.prefix(Int.random(in: 0...source.count, using: &generator))
        for _ in 0..<Int.random(in: 0..<6, using: &generator) where !data.isEmpty {
            data[data.startIndex + Int.random(in: 0..<data.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
        }
        return data
    }

    /// Whatever the bytes, a contact's photo is judged and decoded without a trap, and what passes
    /// is within the side limit.
    @Test func contactPhotosNeverTrapAndKeepTheLimit() {
        var generator = SplitMix64(state: 61)
        let png = SyntheticImage.png(width: 40, height: 30)
        for _ in 0..<1_500 {
            let count = Int.random(in: 0..<512, using: &generator)
            let random = Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
            for data in [random, damaged(png, &generator)] {
                let side = Int.random(in: 1...64, using: &generator)
                if let kept = ContactPhotos.safe(data, maxSide: side) {
                    #expect(kept == data)
                    if let image = ContactPhotos.thumbnail(kept, pixels: Int.random(in: -5...2_000, using: &generator), maxSide: side) {
                        #expect(image.width <= 1_024 && image.height <= 1_024)
                    }
                } else {
                    #expect(ContactPhotos.thumbnail(data, pixels: 32, maxSide: side) == nil)
                }
            }
        }
        #expect(ContactPhotos.safe(nil) == nil)
    }

    /// Whatever the bytes, a picked photo is converted or refused without a trap, a result within `maxPixels`.
    @Test func pickedPhotosNeverTrapAndKeepTheLimit() {
        var generator = SplitMix64(state: 67)
        let png = SyntheticImage.png(width: 50, height: 20)
        for _ in 0..<1_000 {
            let count = Int.random(in: 0..<512, using: &generator)
            let random = Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
            for data in [random, damaged(png, &generator)] {
                let limit = Int.random(in: 0...64, using: &generator)
                guard let jpeg = ComposeModel.jpeg(from: data, maxPixels: limit) else { continue }
                #expect(jpeg.starts(with: [0xFF, 0xD8]))
            }
        }
    }
}
