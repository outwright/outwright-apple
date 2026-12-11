// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// A sheet on the Mac fits the window it opens in, however small: Settings' window is lower than a
/// form's ideal height (#257).
@Suite struct SheetSizeTests {
    @Test func aSheetFitsASmallWindow() {
        for size in [SheetSize.form, .card] {
            for room in [CGFloat(560), 460, 300] {
                let fitted = size.fitted(in: room)
                #expect(fitted.minimum.height < room)
                #expect(fitted.ideal.height < room)
                #expect(fitted.minimum.height <= fitted.ideal.height)
                #expect(fitted.minimum.width == size.minimum.width && fitted.ideal.width == size.ideal.width)
            }
        }
    }

    @Test func aBigWindowOrNoneLeavesTheSheetItsOwnSize() {
        for size in [SheetSize.form, .card] {
            for room in [CGFloat?(1200), nil] {
                let fitted = size.fitted(in: room)
                #expect(fitted.minimum == size.minimum && fitted.ideal == size.ideal)
            }
        }
    }
}
