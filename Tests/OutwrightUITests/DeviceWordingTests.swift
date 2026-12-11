// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// Text written for the phone names the device it shows on: this Mac on the Mac, this iPad on the
/// iPad, in every language the app has.
@Suite struct DeviceWordingTests {
    @Test func theMacAndTheIPadAreNamedWhereThePhoneWas() {
        let text = "The change couldn't be saved on this phone."
        #expect(DeviceKind.phone.naming(text) == text)
        #expect(DeviceKind.pad.naming(text) == "The change couldn't be saved on this iPad.")
        #expect(DeviceKind.mac.naming(text) == "The change couldn't be saved on this Mac.")
        #expect(DeviceKind.mac.naming("Mail couldn't be read from this phone's storage.")
            == "Mail couldn't be read from this Mac's storage.")
        #expect(DeviceKind.pad.naming("This address is already on the phone.") == "This address is already on the iPad.")
        #expect(DeviceKind.mac.naming("It can wake your phone.") == "It can wake your Mac.")
        #expect(DeviceKind.pad.naming("The iPhone's Contacts didn't take the change.")
            == "The iPad's Contacts didn't take the change.")
        #expect(DeviceKind.mac.naming("Save contacts to iPhone") == "Save contacts to Mac")
    }

    @Test func everyTextNamingThePhoneHasItsMacAndIPadTextInEveryLanguage() {
        #expect(DeviceKind.missingVariants(in: .module) == [])
    }
}
