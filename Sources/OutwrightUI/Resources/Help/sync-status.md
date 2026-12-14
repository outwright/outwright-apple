---
id: sync-status
title: What Outwright is doing
---
# What Outwright is doing

While Outwright works for your accounts, a status line says so, with a thin bar under it: at the foot of the mail list on the iPhone and iPad, and at the foot of the sidebar on the Mac. It shows only when the work takes more than a moment, and goes away shortly after the work ends.

The line sums up every account:

- **Checking for mail…:** Outwright is bringing your mail up to date. The bar runs while it does not know how much there is.
- **Downloading 120 of 3,400:** messages are coming in, and the bar fills as they do.
- **Sending your changes:** what you did, such as reading, flagging, moving or deleting mail, on its way to the server.
- **Waiting…:** all of the work waits, and the line says why (see below).

The line steps aside while the undo bar for a move or delete is showing.

## The details

Tap the line (click it on the Mac) to see what Outwright is doing for each account. Each line is one piece of work:

- **Syncing:** bringing a folder up to date with the server.
- **Updating the folder list:** reading which folders the account has.
- **Syncing calendars** and **Syncing contacts:** bringing the account's calendars and address books up to date.
- **Switching between IMAP and JMAP:** the account's mail moving to the protocol its server offers, or back.
- **Downloading messages ahead:** fetching mail before you open it, so it opens at once.
- **Searching the server:** a search that looks beyond the mail on your device.
- **Sending your changes:** your changes on their way to the server.
- **Watching for new mail:** shown only while it cannot watch.

Under each line are the folder, how far the work has got and how many it handles a minute, as far as each is known.

## When work waits

A line that waits says why:

- **Waiting for the server:** the server has not answered yet.
- **Waiting to try again:** the server asked Outwright to wait, or something failed and is tried again shortly.
- **Waiting for the network:** there is no network, or only mobile data and your settings keep this work off it.
- **Waiting for you to sign in:** the server refused the account's password or sign-in. Outwright asks it nothing more until you sign in again, change the password in the account's settings, or pull to refresh.
- **Paused by your settings:** something you turned off in Settings stops it, such as downloading ahead in Mail sync. Work paused this way doesn't show in the status line.

## Last checked

Under each account, **Last checked** says when it last finished bringing its mail up to date with the server.
