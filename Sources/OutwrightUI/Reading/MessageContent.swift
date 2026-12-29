// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient

/// What a message shows once its body is here: as the engine read it (`mail.read`), with the
/// pictures its HTML shows by `cid:` fetched.
public struct MessageContent: Sendable {
    public var to: [MailAddress]
    public var cc: [MailAddress]
    /// Who the owner's own copy of a sent message names as Bcc.
    public var bcc: [MailAddress]
    public var text: String?
    /// Fixed when the content is made: what it shows is found from it then (`shownPictures`,
    /// `hasRemotePictures`), once.
    public let html: String?
    /// This content, apart from every other read: the page made of its HTML is kept by it.
    let source = UUID()
    /// The pictures of its own the HTML shows: what is fetched for the web view.
    let shownPictures: Set<String>
    /// The HTML fetches pictures from elsewhere.
    public let hasRemotePictures: Bool
    public var attachments: [MailPart]
    /// The bytes of the parts the HTML shows by `cid:`, by their normalised Content-ID.
    var pictures: [String: CIDPicture] = [:]
    /// The pictures are being fetched: until they have come, none of them is listed as a file.
    var picturesComing = false
    /// What opening the message found about its protection; nil: nothing.
    var facts: MessageProtection?
    /// The text is shown cut short.
    public var isShortened = false
    /// Shown from its parts, its whole message still on its way: read again once it has come.
    public var fromParts = false
    /// Marked phishing: the message shows its warning, and so do its links.
    public var phishing = false
    /// How it offers to leave its mailing list (`MailMessage.unsubscribe`); nil for none.
    public var unsubscribe: MailUnsubscribe?
    /// What Always download may offer, as the engine would keep it; nil: nothing.
    var pictureOffer: PictureSenderOffer?
    /// It was opened from its protection, but what was inside could not be read as a message.
    public var isUnreadable: Bool { facts?.decryption == .unreadable }
    /// Its header block as Show all headers shows it, one `Name: value` line a field, made once
    /// here: at most `headerLimit` fields, each line cut at `headerLineBytes` bytes.
    public let headerText: String

    /// The most pictures of one message fetched for its `cid:` addresses, and the largest one.
    static let pictureLimit = 50
    static let pictureBytes = 5 << 20
    /// The most bytes of one message's pictures fetched in all.
    static let picturesTotalBytes = 50 << 20
    /// The most header fields shown, as many as the engine reads, and the longest line.
    static let headerLimit = 500
    static let headerLineBytes = 16_384
    /// The most pictures of this message fetched: `pictureLimit`, lower only in a test.
    let pictureLimit: Int

    /// `pictureLimit`, `headerLimit` and `headerLineBytes` are the limits above, lower only in a test.
    init(
        _ message: MailMessage, pictureLimit: Int = MessageContent.pictureLimit,
        headerLimit: Int = MessageContent.headerLimit, headerLineBytes: Int = MessageContent.headerLineBytes
    ) {
        self.pictureLimit = pictureLimit
        to = message.to
        cc = message.cc
        bcc = message.bcc
        text = message.text
        html = message.html
        shownPictures = message.html.map(Self.contentIDsUsed) ?? []
        hasRemotePictures = message.html.map(RemoteContent.mentionsRemote) ?? false
        attachments = message.attachments
        facts = message.protection
        isShortened = message.textShortened
        fromParts = message.fromParts
        phishing = message.phishing
        unsubscribe = message.unsubscribe
        pictureOffer = PictureSenderOffer.of(
            message.picturesAddress ?? "", domain: message.picturesDomain,
            shownAddress: message.picturesAddressShown, shownDomain: message.picturesDomainShown)
        headerText = message.headers.prefix(headerLimit)
            .map { Self.cut("\($0.name): \($0.value)", bytes: headerLineBytes) }
            .joined(separator: "\n")
    }

    /// `line` as it is, or its first scalars that fit in `bytes` of UTF-8 followed by `…`.
    static func cut(_ line: String, bytes: Int) -> String {
        guard line.utf8.count > bytes else { return line }
        var used = 0
        var kept = String.UnicodeScalarView()
        for scalar in line.unicodeScalars {
            let size = String(scalar).utf8.count
            guard used + size <= bytes else { break }
            used += size
            kept.append(scalar)
        }
        return String(kept) + "…"
    }

    /// The attachments listed under the message: what isn't a picture shown inside it.
    /// A picture the HTML shows by `cid:` is not listed, however it was marked, unless it was not
    /// fetched for it (past the 50th, over 5 MB, or not read): then it is listed, to be opened.
    public var files: [MailPart] { files(besideCard: false) }

    /// The attachments listed, without the calendar part when the meeting card shows it.
    public func files(besideCard: Bool) -> [MailPart] {
        let shown = shownPictures
        return attachments.filter { part in
            if besideCard, part.calendar { return false }
            guard part.type.lowercased().hasPrefix("image/"), let cid = part.contentID else { return true }
            let key = CIDSchemeHandler.normalize(cid)
            return !shown.contains(key) || (pictures[key] == nil && !picturesComing)
        }
    }

    static func contentIDsUsed(_ html: String) -> Set<String> {
        var found = Set<String>()
        var rest = html[...]
        var count = 0
        while count < 1_000, let range = rest.range(of: "cid:", options: .caseInsensitive) {
            count += 1
            let tail = rest[range.upperBound...]
            let end = tail.firstIndex { "\"' >)".contains($0) } ?? tail.endIndex
            found.insert(CIDSchemeHandler.normalize(String(tail[..<end])))
            rest = tail[end...]
        }
        return found
    }
}

/// One picture a message's HTML shows by `cid:`: its type, the sender's word, and its bytes.
public struct CIDPicture: Sendable, Equatable {
    public var type: String
    public var data: Data

    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }
}
