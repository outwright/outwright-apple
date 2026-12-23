# Release notes: Mac

## Unreleased

## 0.3.6 (2026-12-23)

Merry Christmas from Outwright!

We planned to start the beta before Christmas, but Christmas got in the way. It will start after New Year instead. This update has no other changes.

### Outwright Vault: encrypted mail on every device

We believe encrypted mail should be easy for anyone to use, without big tech companies being involved. That is why we built the Outwright Vault.

The vault seamlessly syncs all your devices, so you can always read and send encrypted mail on any of them. It doesn't sync your mail, which is handled as usual by your own mail server. It syncs your encryption keys, along with your accounts and calendars.

Each device has its own key, protected by state-of-the-art post-quantum encryption. If a device is ever lost, you can lock it out at any time from another one.

That is what we mean by Simple Digital Independence.

Here is more of what's new in the beta:

- Unsubscribe from a mailing list in one tap, right from the message.
- Automatic replies when you're away, sent by your own server.
- Join online meetings from the invitation, and propose a new time when the one you got doesn't suit you.

By the way, did you know that Outwright can be connected to your AI agent and read and send mails on your behalf?

Which feature do you want the most? Tell us at support@outwright.app, and we will try to prioritize it in our future releases.

Thank you for testing Outwright. We wish you a merry Christmas and a happy New Year!

## 0.3.4 (2026-12-14)

- Outwright checks for updates once a day; you can turn this off in Settings.
- Complete sync took long time
- Several bug fixes

## 0.3.3 (2026-12-12)

- Crash reports are sent to support automatically.
- Bug fixes

## 0.3.2 (2026-12-12)

- Various bug fixes and improvements

## 0.3.1 (2026-12-11)

- Installation via brew
- Visibility improvements in dark mode.
- Bug fixes and improvements.

## 0.3.0 (2026-12-09)

Alpha-1 version of Outwright for Mac.

**Mail**

Connect to any mail server using IMAP, JMAP or Graph. Gmail, Microsoft and your own servers are supported.

- Your own server: JMAP or IMAP for mail and SMTP to send, tested on Stalwart and Dovecot.
- JMAP is used automatically wherever your server offers it, with nothing to set up.
- Any mail host or internet provider with IMAP and SMTP, set up automatically from DNS.
- Gmail and Google Workspace with an app password: mail, calendar and contacts, labels as folders.
- Microsoft 365 and Outlook.com over Microsoft Graph, signed in on Microsoft's own page.
- Send from several addresses on one account, and replies go out from the address the mail came to.
- Search on the server finds older mail and, where your server indexes them, text inside attachments, not only what is on the device.
- Report junk and phishing straight to your server or to Microsoft.

**Encrypted mail**

Send and receive PGP-encrypted mail from any device, free.

- OpenPGP signing and encryption, with Proton Mail, Thunderbird and other standard-compliant software.
- Create a key or import your own; your private key never leaves your devices.
- Recipients' keys found automatically on their domain, keys.openpgp.org and Proton's key server.
- Publish your key, and see whether senders can find it, with the one DNS record to add for your own domain.
- Verify a sender by comparing fingerprints with them another way.
- An encrypted message is never sent as plain text unless you choose to.
- Decrypted mail is never stored in plain text on the device.
- Search encrypted mail by the words in it, without those words being stored. (Plus)

**Calendar**

Your calendars on your own server over CalDAV, on Microsoft 365 and on Google.

- Create, edit and delete events on your server, with reminders and repeats.
- Answer invitations from the message; the meeting lands in your calendar at once.
- Invite guests to your own events; if your server does not send invitations, Outwright mails them.
- Subscribe to any published calendar by an ICS or webcal link, kept up to date.

**Contacts**

Your address books on your own server over CardDAV, on Microsoft 365 and on Google.

- Create, edit and delete contacts, written straight back to the server.
- A contact's card shows your latest mail and events with them.

**Notifications**

New mail at once from any server, with no push service in between.

- New mail shows as it arrives, and is notified, while Outwright runs, also after you quit the app.

**Privacy**

Your mail goes straight between your device and your server, never through ours.

- No copy of your mail, calendar or contacts on our servers.
- Passwords and sign-in tokens only in the device's keychain.
- Every connection encrypted; no plain connections, no silent downgrade.
- Scripts in messages never run, and remote pictures load only when you ask.
- A warning on mail your server marked as phishing, with its links and pictures held back.
- No Outwright account, no ads, and usage statistics only if you say yes.
- Open source at the core: read the code on GitHub and build it yourself.

**Moving your setup**

Bring your accounts, passwords and keys to a new device in one step, never through a cloud.

- Show a code on the new device and scan it with your phone, or copy it across; the setup goes over your local network, encrypted.
- Keep your setup as a file, sealed with a passphrase of your own, and restore it anywhere.
- Each difference between the devices is asked about once, and your answers are remembered.

**Mac**

A native Mac app, with a command line and an MCP server for your AI assistant.

- A native window with sidebar, list and message, and compose and reading windows of their own.
- The `outwright` command reads your mail, calendar and contacts from the Terminal, and changes them with Plus.
- An MCP server lets your AI assistant read your mail, calendar and contacts, on your Mac only, and change them with Plus.
- Sending and deleting by an assistant waits for your approval, unless you allow it for a while.
- Keeps syncing in the background after you quit the app.
- Install with Homebrew or a signed installer; update and uninstall from the app menu.

