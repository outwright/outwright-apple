// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

private func started(_ engine: ScriptedEngine) async throws -> EngineClient {
    let client = EngineClient(connection: engine, name: "test", version: "1")
    _ = try await client.start()
    return client
}

private func contact(_ id: String, _ name: String) -> JSONValue {
    .object(["id": .string(id), "account": .string("a1"), "book": .string("b1"), "name": .string(name),
             "emails": .array([]), "phones": .array([])])
}

@Suite struct ContactsTests {
    @Test func aContactReadsWhatTheCardShows() async throws {
        let engine = ScriptedEngine { request, _ in
            guard request.command == "contacts.get", request.params == ["id": "c3"] else {
                return [ScriptedEngine.error("not_found")]
            }
            let row: JSONValue = .object([
                "id": .string("c3"), "account": .string("a1"), "book": .string("b1"), "name": .string("Maja Server"),
                "given_name": .string("Maja"), "family_name": .string("Server"), "title": .string("Chef"),
                "emails": .array([.object(["label": .string("work"), "value": .string("maja@example.org"), "origin": .number(0)])]),
                "phones": .array([]),
                "addresses": .array([.object(["label": .string("home"), "street": .string("Storgatan 1"), "postal_code": .string("222 22")])]),
                "photo": .bool(true), "change_failed": .bool(true), "photo_failed": .bool(true), "version": .string("v7"),
                "conflict": .object(["name": .string("Maja Mine"), "given_name": .string("Maja"), "family_name": .string("Mine"),
                                     "emails": .array([]), "phones": .array([])])
            ])
            return [ScriptedEngine.result(.object(["contact": row]))]
        }
        let client = try await started(engine)
        let maja = try #require(try await client.contact("c3"))
        #expect(maja.name == "Maja Server" && maja.details.familyName == "Server" && maja.details.title == "Chef")
        #expect(maja.details.emails == [ContactEntry(label: "work", value: "maja@example.org", origin: 0)])
        #expect(maja.details.addresses.first?.postalCode == "222 22" && maja.details.addresses.first?.origin == nil)
        #expect(maja.hasPhoto && maja.changeFailed && maja.photoFailed && maja.version == "v7")
        #expect(maja.conflict?.familyName == "Mine")
        #expect(try await client.contact("c4") == nil, "a contact gone is none")
    }

    @Test func theListReadsEveryPage() async throws {
        let engine = ScriptedEngine { request, _ in
            guard request.command == "contacts.list" else { return [ScriptedEngine.error("not_found")] }
            if request.cursor == "next" {
                return [ScriptedEngine.result(.object(["contacts": .array([contact("c2", "Bo")])]))]
            }
            return [ScriptedEngine.result(.object(["contacts": .array([contact("c1", "Anna")])]), next: "next")]
        }
        let client = try await started(engine)
        let all = try await client.contacts(books: ["b1", "b2"], query: "an")
        #expect(all.map(\.name) == ["Anna", "Bo"])
        let first = try #require(await engine.commands.first)
        #expect(first.params == ["books": "b1,b2", "query": "an", "limit": "500"])
        #expect(try await client.contacts(books: []).isEmpty, "no book chosen lists none")
        _ = try await client.contacts(withEmail: "maja@example.org")
        #expect(await engine.commands.contains { $0.params == ["email": "maja@example.org", "limit": "500"] })
    }

    @Test func aSaveSendsOnlyWhatIsGiven() async throws {
        let engine = ScriptedEngine { _, _ in
            [ScriptedEngine.result(.object(["contact": contact("c5", "Maja Ek")]))]
        }
        let client = try await started(engine)
        var save = ContactSave(id: "c5", version: "v7")
        save.familyName = "Ek"
        save.phones = [ContactEntry(label: "cell", value: "070 1", origin: 2)]
        save.photo = .remove
        #expect(try await client.saveContact(save).id == "c5")
        let sent = try #require(await engine.commands.last)
        #expect(sent.command == "contacts.save")
        #expect(sent.params["id"] == "c5" && sent.params["version"] == "v7" && sent.params["family_name"] == "Ek")
        #expect(sent.params["remove_photo"] == "yes" && sent.params["given_name"] == nil && sent.params["emails"] == nil)
        let phones = try #require(sent.params["phones"]?.data(using: .utf8))
        let decoded = try JSONDecoder().decode([[String: String]].self, from: phones)
        #expect(decoded == [["label": "cell", "value": "070 1", "origin": "2"]])

        var new = ContactSave(book: "b1")
        new.addresses = [ContactPlace(label: "work", street: "Storgatan 1")]
        new.photo = .set(Data([1, 2, 3]))
        _ = try await client.saveContact(new)
        let made = try #require(await engine.commands.last)
        #expect(made.params["book"] == "b1" && made.params["photo"] == Data([1, 2, 3]).base64EncodedString())
        #expect(made.params["id"] == nil && made.params["remove_photo"] == nil)
    }

    @Test func aPhotoIsItsBytesOrNone() async throws {
        let engine = ScriptedEngine { request, _ in
            let data = request.params["id"] == "c1" ? Data([0x89, 0x50]).base64EncodedString() : ""
            return [ScriptedEngine.result(.object(["id": .string(request.params["id"] ?? ""), "data": .string(data)]))]
        }
        let client = try await started(engine)
        #expect(try await client.contactPhoto("c1", fetch: true) == Data([0x89, 0x50]))
        #expect(await engine.commands.last?.params == ["id": "c1", "fetch": "yes"])
        #expect(try await client.contactPhoto("c2") == nil)
    }

    @Test func theWaysOnAndTheCountsNameTheirCommands() async throws {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "contacts.pending": [ScriptedEngine.result(.object(["count": .number(3)]))]
            case "contacts.books":
                [ScriptedEngine.result(.object(["books": .array([.object([
                    "id": .string("b1"), "account": .string("a1"), "name": .string("Contacts"), "read_only": .bool(true),
                    "via": .string("graph")
                ])])]))]
            default: [ScriptedEngine.result(.object(["id": .string("x")]))]
            }
        }
        let client = try await started(engine)
        #expect(try await client.pendingContactChanges(account: "a1") == 3)
        let books = try await client.addressBooks()
        #expect(books.first?.readOnly == true && books.first?.isGraph == true)
        try await client.discardFailedContactChange("c1")
        try await client.retryContactPhoto("c1")
        try await client.resolveContact("c1", keepMine: false)
        try await client.deleteContact("c1")
        try await client.lookForDAVAgain(account: "a1")
        let sent = await engine.commands.map { "\($0.command) \($0.params.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })" }
        #expect(sent.suffix(5) == [
            "contacts.discard_failed [\"id=c1\"]", "contacts.retry_photo [\"id=c1\"]",
            "contacts.resolve [\"id=c1\", \"keep=theirs\"]", "contacts.delete [\"id=c1\"]",
            "accounts.dav_lookup [\"account=a1\"]"
        ])
    }

    @Test func aPersonsEventsAskForTheirAddresses() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["events": .array([])]))] }
        let client = try await started(engine)
        let from = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try await client.events(from: from, to: from.addingTimeInterval(3_600), people: ["maja@example.org", "m@example.org"])
        #expect(await engine.commands.last?.params["people"] == "maja@example.org,m@example.org")
        #expect(try await client.events(from: from, to: from, people: []).isEmpty, "no one's events are none")
    }

    @Test func aContactsBroadcastReadsItsIDs() throws {
        let change = try #require(JSONValue.object([
            "account": .string("a1"), "added": .array([.string("c1")]), "changed": .array([]), "removed": .array([.string("c2")])
        ]).decode(ContactsBroadcast.self))
        #expect(change.account == "a1" && change.added == ["c1"] && change.removed == ["c2"] && change.changed.isEmpty)
    }
}
