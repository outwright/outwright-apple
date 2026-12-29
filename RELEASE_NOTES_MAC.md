# Release notes: Mac

## Unreleased

## 0.4.0 (2026-12-29)

This is the first beta release of Outwright for Mac.

In this first release we expect the most common features to fully work, including our unique features:

- Encrypted mail: OpenPGP, signed and encrypted, with anyone who has a key.
- Outwright Vault: your accounts, calendars and OpenPGP keys backed up and kept the same on your devices, encrypted in your main mailbox. Print the security sheet, and it brings everything back if you lose every device.
- Mail: JMAP or IMAP and SMTP, with Inbox, Sent and Archive downloaded ahead so mail opens at once.
- Microsoft 365 and Outlook.com: mail, calendar and contacts, straight to Microsoft, never through our servers.
- Gmail and Google Workspace: mail, calendar and contacts with an app password, straight to Google.
- New mail: notifications as mail arrives, whenever Outwright runs.
- Accounts: as many as you have, with All inboxes. Sign in on your own server's page, turn an account off on one device, or reset it.
- Formatted mail: fonts, colours, headings, lists, links and pictures.
- Focused Inbox: the mail that matters first, the rest under Other.
- Conversations: a mail and its replies together, opened right in the list.
- Folders: make, rename, move and delete them, keep the ones you use most in Favorites, and drag messages into them.
- Many at once: select several messages and archive, delete, move or flag them together, with Undo.
- Pictures: always download them from the senders you trust.
- Signatures: one for each account.
- Everyday mail: undo send, one-tap unsubscribe, block sender, automatic replies, and sync and alerts per folder.
- Today view: your day at a glance, with the month, your agenda and a + for a new event on any day.
- Calendar: day, work week, week and month views, and subscribed calendars.
- Quick event: click a time in the calendar and write the event right there.
- Meetings: answer invitations from the message, join online, propose a new time, forward.
- Contacts: your address books, with suggestions as you write.
- Sync status: a ring on the account's icon shows what the app is doing; click it for details.
- Dock icon: shows how many unread messages you have.
- Help: short topics in the app, and What's new after each update.
- Faster on large mailboxes: syncing and marking everything read stay quick with hundreds of thousands of messages.

### Report an issue

Help › Report an Issue… sends a message to support, with a diagnostics report or a screenshot if you want, even when your mail account cannot send mail.

### Beta testing

Please try to test the following:

- Different mail servers: your own, Gmail, Microsoft 365 or Outlook.com.
- Encrypted mail, sent and received, with Outwright and with other OpenPGP apps.
- Your vault: turn it on, add a device, add an account or key on one and see it on the other, remove the device again, and bring the vault back with your security sheet on a fresh install.
- Meeting invitations, sent and received.
- Contacts: add, edit and delete one.
- Subscribed calendars.
- Notifications for new mail.

For more info see https://outwright.app

Alpha testers are asked five short questions on the first launch of the beta, once.

### Changes compared to alpha

- Settings is regrouped.
- Reset an account: its mail, calendars and contacts downloaded again, its settings kept.
- One-tap unsubscribe from a mailing list.
- Join online meetings, also from Google and Microsoft links outside the event's notes.
- Install with Homebrew.
- Turn on the Outwright Vault: your OpenPGP keys are backed up, and your accounts, calendars and keys stay in sync on all your devices. A device you already used pairs once after the update.
- Turn an account off on one device while your other devices keep it.
- Automatic replies, for a time period if you like; your server sends them.
- Propose a new time for a meeting, and accept or decline the times your guests propose.
- Forward a meeting, or invite more people to your own event.
- Crash reports are sent to support automatically.
- Outwright checks for updates once a day; you can turn this off in Settings.
- Undo send: a few seconds to take a message back; you can turn it off in Settings.
- Have an OpenPGP key already? Outwright offers the vault once, so your key is never on one device alone.
- The backup file is under Settings › Advanced and asks for a sentence of your own.
- Outwright opens mailto links from other apps.

- Complete sync took long time.
- Various bug fixes and improvements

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

- Visibility improvements in dark mode.
- Bug fixes and improvements.

## 0.3.0 (2026-12-09)

Alpha-1 version of Outwright for Mac.

**Mail**

Connect to any mail server using IMAP, JMAP or Graph. Gmail, Microsoft and your own servers are supported.

- Your own server: JMAP or IMAP for mail and SMTP to send, tested on Stalwart and Dovecot.
- Sign in to your own mail server in the browser, with a passkey where your server has one, so no password is kept on the device.
- JMAP is used automatically wherever your server offers it, with nothing to set up.
- Any mail host or internet provider with IMAP and SMTP, set up automatically from DNS.
- Gmail and Google Workspace with an app password: mail, calendar and contacts, labels as folders.
- Microsoft 365 and Outlook.com over Microsoft Graph, signed in on Microsoft's own page.
- Send from several addresses on one account, and replies go out from the address the mail came to.
- Search on the server finds older mail and, where your server indexes them, text inside attachments, not only what is on the device.
- Report junk and phishing straight to your server or to Microsoft.
- Block sender: mail from a blocked sender goes straight to Junk, on the server where it can filter.
- Show all headers, at the bottom of a message's Show details, lists every header field it came with as text you can select.
- Compose has fonts, sizes, colours, headings, alignment and indents.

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
- Each folder in Settings › Mail sync can be kept up to date, synced when opened, or not synced, and can alert you to new mail as the Inbox does, such as a folder your server's rules fill.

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
- Copy, paste, undo and redo work throughout the app, and Save, Send, Print, Next and Previous Message have their keys.
- The `outwright` command reads your mail, calendar and contacts from the Terminal, and changes them with Plus.
- An MCP server lets your AI assistant read your mail, calendar and contacts, on your Mac only, and change them with Plus.
- Sending and deleting by an assistant waits for your approval, unless you allow it for a while.
- Keeps syncing in the background after you quit the app.
- Install with Homebrew or a signed installer; update and uninstall from the app menu.
- Performance improvements.

