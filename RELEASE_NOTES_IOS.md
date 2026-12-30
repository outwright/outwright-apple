# Release notes: iPhone and iPad

## Unreleased

## 0.4.1 (2026-12-30)

- Add another device is back in Settings › Vault & Devices on iPhone and iPad.

## 0.4.0 (2026-12-29)

This is the first beta release of Outwright for iOS and iPadOS.

In this first release we expect the most common features to fully work, including our unique features:

- Encrypted mail: OpenPGP, signed and encrypted, with anyone who has a key.
- Outwright Vault: your accounts, calendars and OpenPGP keys backed up and kept the same on your devices, encrypted in your main mailbox. Print the security sheet, and it brings everything back if you lose every device.
- Mail: JMAP or IMAP and SMTP, with Inbox, Sent and Archive downloaded ahead so mail opens at once.
- Microsoft 365 and Outlook.com: mail, calendar and contacts, straight to Microsoft, never through our servers.
- Gmail and Google Workspace: mail, calendar and contacts with an app password, straight to Google.
- New mail: notifications as mail arrives on Stalwart, Dovecot, Microsoft, and any IMAP server with a small program of your own.
- Accounts: as many as you have, with All inboxes. Sign in on your own server's page, turn an account off on one device, or reset it.
- Formatted mail: fonts, colours, headings, lists, links and pictures.
- Conversations: a mail and its replies together.
- Favorites: the folders you use most, at the top.
- Swipe actions: choose what a swipe left and right does.
- Everyday mail: undo send, one-tap unsubscribe, block sender, automatic replies, and sync and alerts per folder.
- Calendar: agenda, day, three-day and month views, week views on iPad and in landscape, and subscribed calendars.
- Meetings: answer invitations from the message, join online, propose a new time, forward.
- Contacts: your address books, with suggestions as you write.
- Contacts on your iPhone: save your contacts to the phone's own Contacts app.
- App lock: Face ID or your passcode when the app opens.
- Sync status: a ring on the account's icon shows what the app is doing; tap it for details.
- Fast on large mailboxes, with hundreds of thousands of messages.

### Beta testing

Please report any issues in the app (Help › Report an Issue…) or by email to support@outwright.app.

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

### Mac app

The Mac app is in beta too: https://outwright.app/mac

### Changes compared to alpha

- Settings is regrouped.
- Reset an account: its mail, calendars and contacts downloaded again, its settings kept.
- One-tap unsubscribe from a mailing list.
- Join online meetings, also from Google and Microsoft links outside the event's notes.
- Turn on the Outwright Vault: your OpenPGP keys are backed up, and your accounts, calendars and keys stay in sync on all your devices. A device you already used pairs once after the update.
- Turn an account off on one device while your other devices keep it.
- Automatic replies, for a time period if you like; your server sends them.
- Propose a new time for a meeting, and accept or decline the times your guests propose.
- Forward a meeting, or invite more people to your own event.
- Crash reports are sent to support automatically.
- App lock: Face ID or your passcode each time Outwright opens.
- Undo send: a few seconds to take a message back; you can turn it off in Settings.
- Have an OpenPGP key already? Outwright offers the vault once.
- The backup file is under Settings › Advanced and asks for a sentence of your own.
- Outwright opens mailto links from other apps.

- Various bug fixes and improvements

## 0.3.5 (2026-12-16)

- Notifications could stop working
- Outwright was not ready after opening it from background
- App crash intermitent when in background

## 0.3.4 (2026-12-14)

- Push did not work after some time
- Complete sync took long time
- Various bug fixes

## 0.3.3 (2026-12-12)

- Crash reports are sent to support automatically
- Bug fixes

## 0.3.2 (2026-12-12)

- Crash report improvments

## 0.3.1 (2026-12-11)

- Visibility improvements in dark mode.
- Bug fixes and improvements.

## 0.3.0 (2026-12-09)

Alpha-2 of Outwright for iOS and iPadOS.

- New engine with performance improvements. The first start fetches your mail again; accounts, keys and settings stay, but mail still in the Outbox does not.
- An editor for formatted mail (bold, italic, underline, lists, links) with pictures in the text, also in replies and forwards.
- Encrypted mail you open stays encrypted on your device but is still searchable.
- Support for Gmail or Google Workspace accounts with an app password.
- Send from more than one address per account.
- Microsoft accounts over Microsoft Graph instead of IMAP. Microsoft accounts added before this version ask you to sign in once more for their mail.
- A setup file can be sealed with a passphrase of your own.
- Your setup moves between iPhone, iPad and the Mac too.
- Optional usage statistics in the TestFlight and App Store app, with an initial choice and a switch in Settings. Nothing is sent before you agree; no addresses, hostnames or content are included.
- Send diagnostics opens with diagnostics included, and you choose a reply address from your accounts or send anonymously.
- Report junk and Report phishing.
- A warning on mail your server marked as phishing.
- Each account is named after its domain instead of your name. Its name, and up to three initials on its badge, can be changed in the account's settings.
- Help topics in Settings, and a Learn more link next to what they explain, on OpenPGP keys and encryption.
- The key screen says whether senders can find your OpenPGP key, and gives the one DNS record to add for your own domain.
- Always download pictures from a sender or a domain, chosen beside Download pictures; the list is in Settings. Never for mail in Junk, Deleted, Sent or Drafts.
- Mail sync in Settings: how far back mail is kept on the device, whether it is downloaded ahead so it opens at once (on mobile data too), the largest message and the space it may take.
- A status line at the foot of the mail list while Outwright checks for or downloads mail. Tap it to see what it is doing for each account, and when each last checked for mail.
- Mail over JMAP where your server offers it, such as Stalwart, with nothing to set up. Turning off Use JMAP in the account's server settings keeps it on IMAP.
- What's new shows after each update, and again from Settings.
- Various bug fixes and improvements.

## 0.2.3 (2026-11-21)

- Outwright no longer crashes at launch when an Outlook.com or Microsoft 365 calendar has recurring events.
- Bug fixes, and unnecessary caching removed.

## 0.2.2 (2026-11-20)

- A message moved between folders no longer shows twice when the server never confirmed the move, and mail you have looked back to keeps showing after a move.
- A new iPhone or iPad asks first whether you already use Outwright on another device, and brings your setup from it; the device with your accounts sends it from the account list in Settings.

## 0.2.1 (2026-11-19)

- Make, rename, move and delete your mail folders from the folder list, and make a new folder right from Move to.
- Bringing your setup to another device brings your accounts, keys and signatures but not the app's settings, asks about each difference on its own, and remembers your answers for the next time.
- Search on the server also looks in folders you haven't opened yet, such as Sent right after adding an account.

## 0.2.0 (2026-11-18)

Across the app:

- Add Microsoft 365 and Outlook.com accounts, with mail, calendar and contacts.
- Send and read OpenPGP-encrypted and signed mail, with Proton Mail users and anyone else with a key.
- Outwright runs on iPad, with folders, the message list and the message side by side.
- Every tab has the account avatar, and the drawer follows the tab: folders on Mail, calendars on Calendar, address books on Contacts.
- A problem with an account shows on its avatar, in the drawer, in Settings and on every tab.
- A new account's notifications are on, and the Do Not Disturb bell silences them.
- The app icon shows how many unread messages are in your Inboxes (Focused only while Focused Inbox is on).
- Send diagnostics now says what went wrong for each account (sync, sending and push), and the mail says plainly that it holds no private information, no mail and no details of any account.
- One look for titles, section headers, sheet buttons and colours, and more of the app follows the text size.
- First run, adding an account and Settings work as in Outlook.
- Back up your accounts and OpenPGP keys, or move them to another device, as an encrypted file.
- Move your setup to another device by scanning a code, no file or passphrase needed.
- In dark mode, a message that sets its own colours is shown in dark colours too, and the sun button shows it as written.
- Restoring a setup, from a file or from another device, asks before it replaces a password, your OpenPGP key or settings that differ on this device.
- Push through your own program is "Push for a server without push", under an account's Notifications switch while push from the server is not on.

Mail:

- A new-mail notification now shows the right message, and tapping it opens that message.
- Undo after moving or deleting, multi-select with bulk actions, and clearer unread rows.
- The reading view hides the tab bar, wraps the subject and shows the message at once.
- Search groups its results and shows messages as the inbox does.
- A reply or new message starts writing at the top, above the signature.
- Compose asks before discarding, warns before Send stops, wraps recipients, keeps the original when forwarding, and attaches photos and camera shots.

Calendar:

- Jump to any date, scroll the agenda both ways, and create an event by tapping a time.
- Event details join online meetings and open people; the editor has show as, private and custom repeat.

Contacts:

- A contact whose phone number has no label can be saved again; the Microsoft limits warning no longer shows for your own server's address books.
- A contact opens as a page, its buttons work in two panes, and its card lists events.
- Job title and photo for Microsoft contacts, and a read-only address book says why.

## 0.1.5 (2026-11-16)

Features:

- Push for any IMAP server through your own push worker: "Use your own push worker" on every IMAP account.

- Bug fixes and improvements

## 0.1.4 (2026-11-16)

- Bug fixes and improvements

## 0.1.3 (2026-11-16)

Features:

- New-mail notifications for every account, when iOS lets the app check (may be late or missed).
- Background refresh switch in Settings.
- Bug fixes and improvements

## 0.1.1 (2026-11-13)

- Landscape view.
- Bug fixes and improvements

## 0.1.0 (2026-11-12)

Features:

- Dovecot support.
- General IMAP support.
- Basic Microsoft support.
- Subscribed calendars from a published ICS link.
- Send diagnostics.

Improvements:

- Addresses with non-ASCII characters are sent with SMTPUTF8.
- An organiser's update or cancellation by mail reaches the calendar on the server at once.
- Invitation answers reach the organiser as RFC 6638 says.
- A folder learns of mail moved away elsewhere on servers that answer QRESYNC before [CLOSED].
- Various bug fixes and improvements
