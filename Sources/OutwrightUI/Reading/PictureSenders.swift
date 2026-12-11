// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
import OutwrightClient

/// What the pictures bar offers beside Download pictures: always downloading from the sender's
/// address, and from their domain where the engine would keep it (`pictures_address`,
/// `pictures_domain`: never a mail provider everyone shares, never a public suffix).
public struct PictureSenderOffer: Equatable, Sendable {
    /// The keys the engine keeps and matches by (the domain in IDNA's ASCII form).
    public let address: String
    public let domain: String?
    /// What the menu shows of them: the engine's display form (the domain in Unicode), else the key.
    public let shownAddress: String
    public let shownDomain: String?

    public init(address: String, domain: String?, shownAddress: String? = nil, shownDomain: String? = nil) {
        self.address = address
        self.domain = domain
        self.shownAddress = shownAddress ?? address
        self.shownDomain = domain.map { shownDomain ?? $0 }
    }

    /// The offer for what the engine said, checked again as it is shown: nil for an address that
    /// is none or holds a character that hides (one address made to look like another); the domain
    /// only when it is the address's own and as clean. A shown form that hides anything is not
    /// shown: the key is.
    static func of(
        _ address: String, domain: String?, shownAddress: String? = nil, shownDomain: String? = nil
    ) -> PictureSenderOffer? {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, let local = parts.first, let own = parts.last, !local.isEmpty, isDomain(own),
            !address.unicodeScalars.contains(where: isHidden), address == address.lowercased()
        else { return nil }
        let clean = { (text: String?) in text.flatMap { $0.unicodeScalars.contains(where: isHidden) ? nil : $0 } }
        guard let domain, domain == String(own) else {
            return PictureSenderOffer(address: address, domain: nil, shownAddress: clean(shownAddress))
        }
        return PictureSenderOffer(
            address: address, domain: domain, shownAddress: clean(shownAddress), shownDomain: clean(shownDomain))
    }

    private static func isDomain(_ text: Substring) -> Bool {
        text.contains(".") && !text.split(separator: ".", omittingEmptySubsequences: false).contains(where: \.isEmpty)
    }

    /// A scalar that shows as nothing or a space, or steers the text around it: a space, a
    /// control, a format character (bidi overrides, zero-width ones), a default-ignorable one (the
    /// Hangul fillers, variation selectors) or the blank Braille pattern.
    static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        let properties = scalar.properties
        switch properties.generalCategory {
        case .format, .control, .spaceSeparator, .lineSeparator, .paragraphSeparator: return true
        default: break
        }
        return properties.isWhitespace || properties.isDefaultIgnorableCodePoint || properties.isVariationSelector
            || ["\u{2800}", "\u{3164}", "\u{FFA0}", "\u{115F}", "\u{1160}"].contains(scalar)
    }
}

extension ThreadModel {
    /// Downloads the message's pictures, unless its content may not fetch any or it is in Junk.
    public func allowPictures(_ id: String) {
        guard !shutsContent, let index = items.firstIndex(where: { $0.id == id }),
              items[index].content?.facts?.allowsRemoteContent ?? true
        else { return }
        items[index].allowsRemote = true
    }

    /// Downloads the message's pictures unasked, as the engine says the owner chose (its sender is
    /// on the list), but never in Junk, the Trash, Sent or Drafts, whatever the engine said.
    func allowListedPictures(_ id: String) {
        guard let item = items.first(where: { $0.id == id }), !Self.neverUnasked.contains(folderKind(of: item))
        else { return }
        allowPictures(id)
    }

    /// Where a message's pictures are never downloaded unasked, nor Always download offered.
    static let neverUnasked: Set<MailFolderKind?> = [.junk, .trash, .sent, .drafts]

    /// The message's folder's kind; Junk for a folder the app does not know (yet).
    private func folderKind(of item: ThreadItem) -> MailFolderKind? {
        app.engineFolders.first { $0.id == item.row.folder }?.kind ?? .junk
    }

    /// What Always download offers for the message, as the engine would keep it: nil in Junk, the
    /// Trash, Sent or Drafts, for content that may not fetch pictures at all (changed on the way),
    /// and for a From with no address.
    public func pictureOffer(_ id: String) -> PictureSenderOffer? {
        guard !shutsContent, let item = items.first(where: { $0.id == id }),
            item.content?.facts?.allowsRemoteContent ?? true, !Self.neverUnasked.contains(folderKind(of: item))
        else { return nil }
        return item.content?.pictureOffer
    }

    /// Always downloads pictures from the message's sender (or their domain) from now on: the
    /// engine keeps them on the list, the message's pictures are downloaded, and so are those of
    /// the conversation's other messages the engine now allows.
    public func alwaysAllowPictures(_ id: String, domain: Bool) {
        guard let offer = pictureOffer(id), !domain || offer.domain != nil else { return }
        enqueue { [weak self] in
            guard let self else { return }
            let kept = await app.onEngine { client throws(ClientError) in
                try await client.allowPictures(fromSenderOf: id, domain: domain)
            }
            failed = kept == nil
            guard kept != nil else { return }
            allowPictures(id)
            for other in items where other.id != id && other.content != nil && !other.allowsRemote {
                let otherID = other.id
                let read = await app.onEngine { client throws(ClientError) in try await client.read(otherID) }
                if read?.picturesAllowed == true { allowListedPictures(otherID) }
            }
        }
    }
}

/// What went wrong with the list in Settings: reading it, or taking a sender off.
enum PictureSendersFailure: Equatable, Sendable {
    case load, remove
}

/// The list in Settings of the senders and domains whose pictures are always downloaded, as the
/// engine keeps it, and taking one off.
@Observable @MainActor
final class PictureSendersModel {
    @ObservationIgnored private let app: AppModel
    private(set) var senders: [PictureSenderEntry] = []
    /// What the last read or removal could not do; nil when it was done.
    private(set) var failure: PictureSendersFailure?

    init(app: AppModel) {
        self.app = app
    }

    func load() async {
        let list = await app.onEngine { client throws(ClientError) in try await client.pictureSenders() }
        failure = list == nil ? .load : nil
        // In the order the owner reads them, by what is shown; the key stays what a row is.
        if let list {
            senders = list.sorted { first, second in
                let order = first.shown.localizedStandardCompare(second.shown)
                return order == .orderedSame ? first.sender < second.sender : order == .orderedAscending
            }
        }
    }

    func remove(_ sender: String) async {
        let done = await app.onEngine { client throws(ClientError) in
            try await client.forgetPictures(sender)
            return true
        }
        failure = done == nil ? .remove : nil
        if done != nil { senders.removeAll { $0.sender == sender } }
    }
}
