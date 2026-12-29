# Outwright

**Simple Digital Independence.** Your mail server, on your iPhone and iPad, with nothing in between.

Outwright is a free, open-source mail, calendar and contacts app for iPhone and iPad that talks straight
to your mail server. It follows a familiar Outlook-style workflow, without sending your mail
through anyone else's servers.
Website: [outwright.app](https://outwright.app).

**Beta.** To join, sign up on [outwright.app](https://outwright.app/ios#join) and install it
straight away with TestFlight. It is a beta: expect rough edges, and keep another way to
reach your mail while you try it. What each release brings is in
[RELEASE_NOTES_IOS.md](RELEASE_NOTES_IOS.md) for iPhone and iPad and
[RELEASE_NOTES_MAC.md](RELEASE_NOTES_MAC.md) for the Mac.

**On the Mac** (macOS 26 or later), Outwright installs with Homebrew,
`brew install -y outwright/tap/outwright`, or from the installer (a `.pkg`) on this repository's
[releases](../../releases).

## What works in the beta

- **Encrypted mail:** OpenPGP, signed and encrypted, with anyone who has a key. In the TestFlight and App Store app only (see below).
- **Outwright Vault:** your OpenPGP keys, which can't be remembered, backed up with your accounts and calendars and kept in sync on every device, in an encrypted vault in your main mailbox: post-quantum, with AES-256, ML-KEM-1024 with X25519 for the keys that open it, and every change to who opens it signed with P-256 and ML-DSA-87. Each device has keys of its own, a removed device is cut off, and a printed security sheet brings everything back. In the TestFlight and App Store app only; free with up to two devices, any number with Plus.
- **Mail:** [JMAP](STANDARDS.md#mail-jmap) or [IMAP](STANDARDS.md#mail-imap), and SMTP to send: read, write, search, folders, and older mail fetched as you scroll. Where the server offers JMAP, the app uses it. User selectable to use IMAP. Mail in Inbox, Sent and Archive is downloaded ahead, as far back as you keep mail, so it opens at once.
- **Microsoft 365 and Outlook.com:** mail, calendar and contacts, the app talking to Microsoft directly, without passing through our servers. In the TestFlight and App Store app only, for now; a build of your own does not have it yet.
- **Gmail and Google Workspace:** mail, calendar and contacts with an app password you make at Google, the app talking to Google directly. Gmail's labels are folders, and All Mail is the archive.
- **New mail:** notifications, if you turn them on: [as mail arrives](STANDARDS.md#push) on Stalwart, on Dovecot with [our script](https://outwright.app/push/dovecot), on Microsoft accounts, and on any other IMAP server through [a small program of your own](https://outwright.app/push/worker); otherwise when iOS lets the app check, which can be late. While the app is open, and on the Mac whenever it runs, new mail shows as it arrives: over JMAP where the server offers it, by IDLE on others.
- **Accounts:** as many as you have, each with its own inbox, and All inboxes for all of them at once. Sign in on your own server's page, with no password typed into the app, where the server offers it. Turn an account off on one device while your other devices keep it, or reset it to download its mail, calendars and contacts again from the server.
- **Formatted mail:** fonts, sizes, colours, headings, lists, alignment, links and pictures in the text, also in replies and forwards.
- **Everyday mail:** undo send; unsubscribe in one tap (one-click, RFC 8058, or `List-Unsubscribe`); block a sender, filtered on the server by Sieve where it can; automatic replies (Sieve vacation, JMAP VacationResponse, Graph); per-folder sync and new-mail alerts.
- **Calendar:** [CalDAV](STANDARDS.md#calendars): agenda, day, three-day and month views; events created, edited and deleted on your server. You can also subscribe to a published calendar (an ICS link, `webcal:` too), shown beside your own.
- **Invitations:** respond to invitations directly from the message, and the meeting appears in your calendar. Meeting invitations are sent to your guests, by mail when your server does not send them.
- **Meetings:** join from the event, propose a new time, forward a meeting.
- **Contacts:** [CardDAV](STANDARDS.md#contacts): your address books, edited on your server, and suggestions as you write.
- **App lock:** Face ID or the passcode each time the app opens (iPhone and iPad).
- **What the app is doing:** a ring on an account's icon while Outwright syncs, downloads ahead, searches the server or sends your changes. Tap the icon of the account you are in, or click the ring on the Mac, for the details and when the account was last checked.

The TestFlight and App Store app offers optional usage statistics: account/service types and available
software versions, screen and action counts, and app/build/iOS versions. Nothing is sent before you
agree, and Settings lets you change your choice. No addresses, hostnames, content or identifiers are
sent. Open-source builds have no reporting module. See the [privacy policy](https://outwright.app/privacy).

## Why Outwright exists

Outlook always goes through Microsoft. Outwright goes straight to your server.

Even when you add an account on your own mail server, Outlook for iOS does not talk to that
server itself: it hands the account to Microsoft's cloud, which logs in to your server with
your password and keeps a copy of your mail on Microsoft's servers. If you run your own server
to keep your mail to yourself, that defeats the point.

Outwright keeps the familiar workflow and drops the detour: the app logs in to your server
itself, and your password stays in the iPhone's keychain.

It is part of a bigger idea: your mail identity should be yours. Your own domain and address,
on your own server or with a provider you choose, and the freedom to change either without
losing who you are. Outwright starts with the app, and everything it does follows open
standards, so nothing ties you to us.

No AI assistant: Outwright does mail, calendar and contacts, and does them well.

## Who it is for

- Self-hosters, who run their own mail server and want an iPhone and iPad app that talks to it directly.
- Anyone with email from their internet provider or a mail host. Most of them offer IMAP, so
  Outwright talks to their server directly, as it does to your own.
- Anyone who cares about privacy and wants their mail, calendar and contacts kept out of other
  companies' clouds.

Keep your accounts together in Outwright: your own domain, a work address, an old one or two.
Each has its own inbox, All inboxes shows them together, and calendars and contacts stay in
sync with each server.

## Coming next

Gmail with Google sign-in, so no app password is needed.

## Servers

Supported today:

- **[Stalwart](https://stalw.art) 1.1.** It has every protocol Outwright uses in one server, mail over JMAP among them, and sends Web Push, which is how new-mail notifications reach the phone.
- **[Dovecot](https://www.dovecot.org) 2.4, with Postfix 3.10 and Radicale 3.5,** as Debian 13
  ships them. Radicale does not send invitations itself, so Outwright mails them to your guests.
  Instant new-mail notifications need [our push script](https://outwright.app/push/dovecot). For addresses with letters such as å before
  the `@`, Dovecot needs `mail_utf8_extensions = yes`; without it Postfix bounces them.
- **Any other IMAP server that follows the standards,** which is what most internet providers and mail hosts run. Mail goes over JMAP where that server also offers it at its own address (`/.well-known/jmap` on the IMAP server's name); over IMAP, IDLE, NOTIFY, MOVE, CONDSTORE, QRESYNC, SPECIAL-USE, COMPRESS, ESEARCH and BINARY are used where the server has them, and not needed where it does not.

Every build is tested against Stalwart and Dovecot before it goes out; [TESTING.md](TESTING.md)
says how.

### What a server needs

A few things are required, all of them on purpose:

- **A certificate the iPhone trusts.** For your own CA, install it on the phone as a
  configuration profile.
- **SMTP authentication.** A server that relays by IP address, or after an IMAP login, is not
  used.
- **Passwords only inside TLS,** with IMAP LOGIN and SMTP AUTH PLAIN or LOGIN. A server that
  offers only CRAM-MD5 or SCRAM, or refuses LOGIN even over TLS, cannot be signed in to.
- **IMAP over TLS:** no POP3 and no unencrypted connections
  ([STANDARDS.md](STANDARDS.md#deliberately-not-supported) says why).
- **IMAP4rev1 announced.** Servers that speak IMAP4rev2 announce it too in practice.
- **Automatic setup** reads [DNS SRV records](STANDARDS.md#finding-the-servers), then tries
  `imap.<domain>` and `smtp.<domain>`. Anything else is entered by hand.

Depending on your server: addresses with letters such as å, ä or ö before the `@` go only
through a server that offers SMTPUTF8 (RFC 6531); with another, the message is not sent and
says why. Such letters in the domain always work.

If you try another server, tell us how it goes in an
[issue](../../issues).

## Private by design

Your mail, calendar and contacts never pass through our servers. Passwords live only in the
iPhone's keychain, and every connection is encrypted.

Optional new-mail notifications use our push relay. iOS does not let an app keep a connection
to your server open in the background; Apple has built it that way. The only way to wake the app
is Apple's push service, and only the app's developer can send through it.

Our push relay is that sender. Your server sends it an encrypted ping, and the relay asks Apple
to wake your phone. The relay sees none of your mail: no message, sender, recipient, subject or
address. The app then fetches the new mail from your server itself. Without the relay,
Outwright works the same, except that it tells you about new mail only when iOS lets it check,
which can be late.

Mail is treated as hostile: nothing in a message runs, and nothing is fetched from the internet
unless you ask for its pictures. Read our [privacy policy](https://outwright.app/privacy). Every
specification Outwright follows is listed in [STANDARDS.md](STANDARDS.md).

## Free and open source

The beta is free. Outwright will be available in free and paid versions, with different levels
of support. Both versions connect directly to your servers. The core is open source, in this
repository, so you can also build it yourself. OpenPGP encryption is in the App Store app only,
where it is free; a build of your own does not have it.

## Building

You need a Mac with Xcode, [Go](https://go.dev), [XcodeGen](https://github.com/yonaskolb/XcodeGen)
and [SwiftLint](https://github.com/realm/SwiftLint); `make` installs gomobile with Go when it is
missing. Everything runs through `make`:

- `make build`: the engine, bound for iOS with gomobile from
  [outwright-engine](https://github.com/outwright/outwright-engine) at the version
  `EngineBind/go.mod` pins (Go fetches it), the Swift package, the iOS app for the simulator and the Mac app;
  it also writes `App/Outwright.xcodeproj` to open in Xcode (run it after every pull).
- `make test`: every unit test, SwiftLint and the engine's tests, with nothing built that a test
  does not need; run it before you open a pull request. `make ci` runs `make build`, `make test`
  and the unit tests built optimized.

## Contributing

Issues are welcome. Until the beta is done we are very restrictive with pull requests: open an issue first and ask before you start on a change. [TESTING.md](TESTING.md) says how changes are tested.

Outwright is developed in a private repository and published here. A pull request is not
merged on GitHub: the maintainer brings it home, runs the integration tests on it, and lands it
with you as the commit's author. It appears here with the next release, and the pull request is
closed with a link to its commit.

By opening a pull request you license your contribution under the same terms as the project (MIT OR Apache-2.0). There is no contributor agreement to sign and no sign-off line to add. A pull request that changes an icon is refused, since Agiletto AB owns all icons; open an issue if a change is needed.

## Licence

Licensed under either of [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE), at your option.

The Outwright icons, the app's and those in its interface, are not covered by that licence: they are copyright Agiletto AB, free to use in a build you make for yourself and not to be redistributed, as [LICENSES/LicenseRef-outwright-icons.txt](LICENSES/LicenseRef-outwright-icons.txt) says.
