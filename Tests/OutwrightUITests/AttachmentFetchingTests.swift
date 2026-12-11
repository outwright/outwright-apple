// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// An attachment tapped in a message: its row shows it is being fetched, a tap meanwhile fetches
/// nothing more, and one that can't be had or written for Quick Look is said.
@MainActor @Suite struct AttachmentFetchingTests {
    private func world() async throws -> (MailWorld, String) {
        var message = ""
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            message = await mail.add(anna)
            await mail.setBody(message, FakeMailEngine.Body(parts: [FakeMailEngine.Part(name: "faktura.pdf")]))
        }
        return (world, message)
    }

    @Test func theRowBeingFetchedShowsItAndATapMeanwhileFetchesNothingMore() async throws {
        let (world, message) = try await world()
        let fetching = AttachmentFetching()
        await world.mail.hold("mail.attachment")
        let first = Task { await fetching.fetch(0, of: message, from: world.app) }
        try await world.mail.whenHeld("mail.attachment")
        #expect(fetching.isFetching(0))
        #expect(await fetching.fetch(0, of: message, from: world.app) == nil)
        await world.mail.release("mail.attachment")
        let data = try #require(await first.value)
        #expect(data.name == "faktura.pdf")
        #expect(!fetching.isFetching(0))
        #expect(!fetching.unavailable)
        #expect(await world.commands("mail.attachment").count == 1)
    }

    @Test func anAttachmentThatCannotBeHadIsSaid() async throws {
        let (world, message) = try await world()
        let fetching = AttachmentFetching()
        await world.mail.fail("mail.attachment")
        #expect(await fetching.fetch(0, of: message, from: world.app) == nil)
        #expect(fetching.unavailable)
        #expect(!fetching.isFetching(0))
    }

    @Test func aQuickLookFileThatCannotBeWrittenIsSaid() throws {
        let pdf = ShownAttachment(
            file: MailAttachmentData(name: "faktura.pdf", type: "application/pdf", data: AttachmentContentTests.pdf))
        #expect(pdf.presentation == .quickLook)
        guard case .notWritten = AttachmentRoute(pdf, write: { _ in nil }) else {
            Issue.record("a file not written is said")
            return
        }
        let url = URL(fileURLWithPath: "/tmp/faktura.pdf")
        guard case .quickLook(let shown) = AttachmentRoute(pdf, write: { _ in url }) else {
            Issue.record("a file written is shown")
            return
        }
        #expect(shown == url)
    }
}
