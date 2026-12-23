# Release notes: iPhone and iPad

## Unreleased

## 0.3.6 (2026-12-23)

Merry Christmas from Outwright!

We planned to start the beta before Christmas, but Christmas got in the way. It will start after New Year instead. This update also fixes a crash that could happen while the app was in the background.

### Outwright Vault: encrypted mail on every device

We believe encrypted mail should be easy for anyone to use, without big tech companies being involved. That is why we built the Outwright Vault.

The vault seamlessly syncs all your devices, so you can always read and send encrypted mail on any of them. It doesn't sync your mail, which is handled as usual by your own mail server. It syncs your encryption keys, along with your accounts and calendars.

Each device has its own key, protected by state-of-the-art post-quantum encryption. If a device is ever lost, you can lock it out at any time from another one.

That is what we mean by Simple Digital Independence.

Here is more of what's new in the beta:

- App lock with Face ID or your passcode.
- Unsubscribe from a mailing list in one tap, right from the message.
- Automatic replies when you're away, sent by your own server.
- Join online meetings from the invitation, and propose a new time when the one you got doesn't suit you.

By the way, did you know that the Mac version of Outwright can be connected to your AI agent and read and send mails on your behalf?

Which feature do you want the most? Tell us at support@outwright.app, and we will try to prioritize it in our future releases.

Thank you for testing Outwright. We wish you a merry Christmas and a happy New Year!

## 0.3.5 (2026-12-16)

This is a correction release for Alpha-2 of Outwright for iOS and iPadOS. 

A known fault is a rare crash while the app is in the background. This release adds better handling of crash reports and correction of possible reasons for that crash to happen.

### Alpha testing

The engine is new in 0.3.0 and more performant. Test it for performance, if possible with several large mailboxes.

Full support for encrypted mail. Please test it if possible towards other OpenPGP compatible software.

Please report any issues in the app (Help › Report an Issue…) or by email to support@outwright.

The beta is planned to commence before Christmas.

For more info see https://outwright.app

### Mac app

The mac app is now available for alpha testing. For more info see https://outwright.app/mac

## Changes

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
1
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
