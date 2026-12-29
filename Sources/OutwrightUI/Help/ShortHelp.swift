// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import SwiftUI

/// A short explanation built into the app, in the interface's language: a few plain sentences, then
/// Read more, linking to the full article on outwright.app (where its video is). It opens as a page:
/// in place in the Mac's Settings, pushed on the phone.
public struct ShortHelpLink: View {
    private let label: Text
    private let title: Text
    private let paragraphs: [Text]
    private let article: URL?

    public init(_ label: Text, title: Text, paragraphs: [Text], article: URL?) {
        self.label = label
        self.title = title
        self.paragraphs = paragraphs
        self.article = article
    }

    public var body: some View {
        PageLink {
            ShortHelpPage(title: title, paragraphs: paragraphs, article: article)
        } label: {
            Label { label } icon: { Image(systemName: "questionmark.circle") }
                .foregroundStyle(.tint)
        }
    }
}

/// The short explanation's page: its sentences, and Read more.
struct ShortHelpPage: View {
    let title: Text
    let paragraphs: [Text]
    let article: URL?

    var body: some View {
        Form {
            Section {
                ForEach(paragraphs.indices, id: \.self) { index in
                    paragraphs[index]
                }
            }
            if let article {
                Section {
                    Link(destination: article) {
                        Label { Text(ui: "Read more on outwright.app") } icon: {
                            Image(systemName: "arrow.up.right.square")
                        }
                    }
                    .foregroundStyle(.tint)
                }
            }
        }
        .navigationTitle(title)
        .inlineNavigationTitle()
    }
}

/// The short explanations of the backup file and its passphrase, which the open app and a keeper's
/// pages both offer.
public enum ShortHelp {
    /// An article's address tagged as reached from the app's short help, so the site's statistics show
    /// these visits by their source (`utm_source=outwright-app`, `utm_medium=in-app-help`) and topic.
    public static func fromApp(_ address: String, topic: String) -> URL? {
        guard var parts = URLComponents(string: address) else { return nil }
        parts.queryItems = [
            URLQueryItem(name: "utm_source", value: "outwright-app"),
            URLQueryItem(name: "utm_medium", value: "in-app-help"),
            URLQueryItem(name: "utm_campaign", value: topic)
        ]
        return parts.url
    }

    /// The paragraphs of backupFile's short help, as the String Catalog keys them.
    static let backupFileTexts: [String] = [
        """
            A backup file is a copy of your setup as it is right now: your accounts, passwords, calendars and \
            keys, locked with a sentence you choose.
            """,
        """
            It holds your own OpenPGP keys and the keys you have approved for others, so nothing has to be \
            checked again.
            """,
        """
            Use it if you don't use the vault, or want a copy of your own. Open it on another device under \
            Settings › Devices › Restore from a file.
            """,
        """
            It's a copy, not kept in sync: make a new one when your setup changes. Keep the file and the \
            sentence apart; anyone with both can read your mail.
            """
    ]

    @MainActor public static func backupFile() -> ShortHelpLink {
        ShortHelpLink(
            Text(ui: "About backup files"), title: Text(ui: "Backup files"),
            paragraphs: backupFileTexts.map { Text(ui: LocalizedStringKey($0)) },
            article: ShortHelp.fromApp("https://outwright.app/help/backup-file", topic: "backup-file"))
    }

    /// The paragraphs of passphrase's short help, as the String Catalog keys them.
    static let passphraseTexts: [String] = [
        """
            Your backup file is locked with a sentence only you would think of, seven words or more. A \
            sentence is easier to remember than a password and far harder to guess.
            """,
        """
            Make it unusual: "Our neighbour's tortoise escaped twice during the barbecue" is good (don't use \
            this one). Write it down and keep it apart from the file. Without it, nobody can open the file, \
            not even us.
            """
    ]

    @MainActor public static func passphrase() -> ShortHelpLink {
        ShortHelpLink(
            Text(ui: "Learn more"), title: Text(ui: "Choosing a passphrase"),
            paragraphs: passphraseTexts.map { Text(ui: LocalizedStringKey($0)) },
            article: ShortHelp.fromApp("https://outwright.app/blog/a-sentence-for-a-passphrase", topic: "passphrase"))
    }
}
