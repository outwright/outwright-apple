// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if canImport(Contacts)
import Contacts
import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// How an account's contact is written into the phone's Contacts, and when the phone's copy is the
/// same already (no save made).
@Suite struct PhoneContactsFillTests {
    private func filled(_ details: ContactFields) -> CNMutableContact {
        let contact = CNMutableContact()
        SystemPhoneContacts.fill(contact, details, photo: nil)
        return contact
    }

    @Test func aPersonKeepsTheirNamesAndWork() {
        let contact = filled(ContactFields(givenName: "Bo", familyName: "Ek", organization: "Ek AB", title: "Chef"))
        #expect(contact.contactType == .person)
        #expect([contact.givenName, contact.familyName, contact.organizationName, contact.jobTitle]
            == ["Bo", "Ek", "Ek AB", "Chef"])
    }

    @Test func aContactWithOnlyACompanyIsAnOrganisation() {
        let contact = filled(ContactFields(organization: "Ek AB"))
        #expect(contact.contactType == .organization)
        #expect(contact.givenName.isEmpty)
    }

    @Test func aContactWithOnlyAShownNameHasItAsTheGivenName() {
        let contact = filled(ContactFields(displayName: "Bo på hörnet"))
        #expect(contact.contactType == .person)
        #expect(contact.givenName == "Bo på hörnet")
    }

    @Test func addressesNumbersAndPlacesAreWrittenWithTheirLabels() {
        let contact = filled(ContactFields(
            givenName: "Bo", emails: [ContactEntry(label: "work", value: "bo@example.org")],
            phones: [ContactEntry(label: "cell", value: "+46 70 000 00 00"), ContactEntry(value: "08-000 00 00")],
            addresses: [ContactPlace(label: "home", street: "Gatan 1", locality: "Kungälv", postalCode: "442 30")]))
        #expect(contact.emailAddresses.map { $0.value as String } == ["bo@example.org"])
        #expect(contact.emailAddresses.first?.label == CNLabelWork)
        #expect(contact.phoneNumbers.map(\.value.stringValue) == ["+46 70 000 00 00", "08-000 00 00"])
        #expect(contact.phoneNumbers.map(\.label) == [CNLabelPhoneNumberMobile, nil])
        #expect(contact.postalAddresses.first?.value.city == "Kungälv")
        #expect(contact.postalAddresses.first?.label == CNLabelHome)
    }

    /// vCard TYPEs to Contacts labels: the phone-only ones only for numbers, an unknown one kept.
    @Test func labelsFollowTheVCardTypes() {
        #expect(SystemPhoneContacts.label("", phone: false) == nil)
        #expect(SystemPhoneContacts.label("HOME", phone: false) == CNLabelHome)
        #expect(SystemPhoneContacts.label("other", phone: true) == CNLabelOther)
        #expect(SystemPhoneContacts.label("mobile", phone: true) == CNLabelPhoneNumberMobile)
        #expect(SystemPhoneContacts.label("main", phone: true) == CNLabelPhoneNumberMain)
        #expect(SystemPhoneContacts.label("iphone", phone: true) == CNLabelPhoneNumberiPhone)
        #expect(SystemPhoneContacts.label("fax", phone: true) == CNLabelPhoneNumberOtherFax)
        #expect(SystemPhoneContacts.label("pager", phone: true) == CNLabelPhoneNumberPager)
        #expect(SystemPhoneContacts.label("cell", phone: false) == "cell")
        #expect(SystemPhoneContacts.label("boat", phone: true) == "boat")
    }

    @Test func theSameFieldsAreTheSameAndAnyChangeIsNot() {
        let details = ContactFields(
            givenName: "Bo", familyName: "Ek", emails: [ContactEntry(label: "work", value: "bo@example.org")],
            phones: [ContactEntry(label: "cell", value: "070")], addresses: [ContactPlace(label: "home", street: "Gatan 1")])
        #expect(SystemPhoneContacts.same(filled(details), filled(details)))

        var changes: [ContactFields] = []
        for edit: (inout ContactFields) -> Void in [
            { $0.familyName = "Ekh" }, { $0.title = "Chef" },
            { $0.emails = [ContactEntry(label: "home", value: "bo@example.org")] },
            { $0.phones = [ContactEntry(label: "cell", value: "071")] },
            { $0.addresses = [ContactPlace(label: "home", street: "Gatan 2")] },
            { $0 = ContactFields(organization: "Ek AB") },
        ] {
            var changed = details
            edit(&changed)
            changes.append(changed)
        }
        for changed in changes {
            #expect(!SystemPhoneContacts.same(filled(details), filled(changed)))
        }
    }
}
#endif
