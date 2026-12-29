---
id: jmap
title: Mail over JMAP
---
# Mail over JMAP

JMAP is a newer standard than IMAP for reading mail on a server. Where your server offers it, Outwright fetches your mail over JMAP: it asks only for what changed since the last time, and hears of new mail as it arrives.

## Adding an account

There is nothing to choose. Add the account as usual. When the server offers JMAP, Outwright finds it and moves the account's mail there by itself. Stalwart offers JMAP; Dovecot does not, and its accounts stay on IMAP.

Sending still goes through SMTP, and calendars and contacts through CalDAV and CardDAV.

## Use JMAP

The setting is in Settings › Accounts › your account › **Server settings**. It shows only when the server offers JMAP, and it is on.

- **On:** the account's mail comes over JMAP.
- **Off:** the account keeps to IMAP, whatever the server offers.

Nothing is lost when you switch. Changes that have not reached the server yet go over the old protocol while the server still answers there, else over the new one, and your folders, favourites and settings stay as they are. While the account moves, the status line shows that Outwright is working, and its details say Switching between IMAP and JMAP.

## When JMAP stops working

If the server stops offering JMAP, Outwright moves the account back to IMAP after it has been refused a few times in a row. A lost network or a server that is slow to answer does not move it.
