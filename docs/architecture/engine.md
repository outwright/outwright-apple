# Outwright: the engine

**Status:** the architecture of the engine inside, a living contract under the [overall architecture](../architecture.md), which holds the parts, the hosts and the rules across the whole. This document holds how the engine is built: its layers and what may import what, its packages, how fast it is, how a command runs, the gate, sync, its connections and the queue of pending changes, what a host that suspends it gets, and how it is tested. The protocol a client speaks to it is [`protocol.md`](protocol.md). On a desktop the engine runs as a daemon so that every client there (the app, the command line, an agent) shares one sync, one store and one gate, and works whether an app is open or not.

## Layers

```text
transport      the protocol server, the router, the jobs, the gate
    ↓
commands       one handler per command: workflow, what to ask the owner
    ↓
services       business rules and invariants, one package per area
    ↓
store          the only way to SQLite             adapters   one per protocol or system service
```

`model` holds the shared types (message, folder, event, contact, task, account) and is reachable from every layer.

- **Transport** decodes a request, checks the gate, calls one command, and shapes the answer for its channel. It holds no mail logic and never touches the store.
- **A command owns workflow; a service owns invariants.** Sequence, branching, when to ask the owner: command. What makes a message valid to send, how a pending change is replayed, what a folder path is: service. When a rule starts appearing in two commands, it belonged in a service.
- **The store** is the only way to the database, and it owns the schema and its migrations. It never holds decrypted mail decrypted: what a protection decrypted (a message's subject, preview and words) and a draft to be encrypted are kept encrypted through a sealer the build sets (`store.Sealer`), under a key held only in this device's secret store, and search finds such mail by fingerprints of its whole words. Which rows are kept so is decided inside the store from the row itself, never by a caller. Deleted content is overwritten (`secure_delete`, and FTS5's), never left in the file.
- **Adapters** wrap one protocol or one system service each and know nothing of the product. A service takes one through a small interface, so tests can fake it. Nothing else in the engine speaks to the outside.
- **The hosts** sit on top: the daemon's composition (`cmd/outwrightd`) serves the engine on its socket, and the binding an app links (`mobile/app`) opens it in the app's process. Both start it through `compose`, the code every composition shares.

## Who may import whom

The open module, `engine/`, held by `engine/arch_test.go`:

| Package kind | May import |
|---|---|
| transport | commands, model, the protocol package, platform |
| commands | the commands package (the catalog a command joins), services, model, the protocol package |
| services | other services, store, adapters, model, platform |
| store | model |
| adapters | other adapters (IMAP on connections and MIME), model |
| platform | its own interfaces (`platform/darwin` implements `platform`), model |
| mobile | other mobile packages, compose, platform, model |
| fakes (test support) | other fakes, adapters, model; nothing in the product imports them |
| model, the protocol package | nothing in the product |
| client | the protocol package, other client packages |

Nothing imports upward. The compositions (`cmd/…`, and `compose/`) may construct every layer; everything else follows the table. A client (`client/…`) imports only the protocol package and other client packages: borrowing a service's type to render it is as much a dependency as calling it. Only a client's end-to-end test reaches past it, to run an engine on the fakes through `compose/composetest`, and the protocol package's document test, which reads the catalog of a composed engine. CGo is in `platform/darwin` alone.

The closed module depends on the open one and never the reverse, and has an import table of its own, held the same way. A feature (OpenPGP, S/MIME, Microsoft, Plus, the push methods) builds on the open layers and never imports another feature: what one says of another goes through an extension point, and only the compositions (`full`, `cmd/…`, the bindings an app links) and the end-to-end harnesses (`e2e`, `e2etwin`) name them together.

Every rule in this section is held by a test: a rule is added here with the test that holds it.

## The packages

The open module, `engine/` (published on its own as the open engine):

| Package | Job |
|---|---|
| `cmd/outwrightd`, `cmd/outwright` | the open build's daemon, and its command line and MCP server |
| `compose`, `compose/composetest` | what every composition shares (the open registry, starting an engine); the open engine on the fakes, for the clients' end-to-end tests |
| `transport` | the socket, the router, the jobs and the gate |
| `protocol` | the protocol in code: requests, events, codes, the catalog's types, settings, transfers |
| `client`, `client/cli`, `client/mcp`, `client/dates`, `client/names` | reaching the daemon (starting it when none runs); the CLI; the MCP server; reading a day, a time or a name as a person or an agent writes it |
| `commands`, `commands/…` | the registry and the catalog; the commands by area: accounts, mail, calendar, contacts, sync, push, settings, setup, transfers, diagnostics |
| `services/accounts`, `services/gmail` | finding servers, checking a sign-in, the providers a build carries and its sources of what needs the owner's attention, the secrets; the Gmail provider |
| `services/mail`, `services/mail/writing` | mail sync and the queue of pending changes (the outbox among them); writing a message, reply or forward |
| `services/davsync`, `services/calendar`, `services/contacts`, `services/syncerr` | calendars and contacts over CalDAV, CardDAV or Graph, subscribed calendars, invitations, reminders; their rules; the sync failures both share |
| `services/setup` | bringing a setup here and taking one elsewhere, part by part, asking the owner each difference |
| `services/push`, `services/notices` | push: the relay device, a relay subscription per account and the method that makes the server push to it, kept by itself (a failure a wait can mend never switches an account off, and one it cannot is never tried again on a schedule; an account whose Notifications switch is on gets push set up again; Inbox mail a background refresh brought that came without a push has its account checked, at most hourly); new mail announced where the engine does it itself (the Mac's daemon) |
| `services/diagnostics` | the journal of typed codes, the engine's work summed per day, account and kind, and their export: codes, counts and times, never text |
| `store` | SQLite, its schema and migrations |
| `adapters/…` | one per protocol or service: connections, IMAP, SMTP, MIME, DAV, iCalendar, vCard, Graph, JMAP, OAuth, DNS over HTTPS, the relay, the setup file; and the HTTP client every one of them shares (`adapters/httpx`) |
| `platform`, `platform/darwin`, `platform/fake` | the operating system's services as interfaces; the Mac's; the scripted ones for tests and the systems without their own |
| `fakes/…` | in-process fake servers for every protocol, test support |
| `mobile/app`, `mobile/check` | the engine as an app links it (lifecycle and bytes only, the app's services as interfaces); every package an app links, checked to build for it |

The full build's closed module adds, each as a package of its own behind the open extension points: the full composition, the Microsoft provider, OpenPGP, S/MIME, Plus, the acting MCP tools, the push methods beyond JMAP's, the full engine as an app links it, and its end-to-end suites. It is not in the open repository.

## Speed

The engine is very, very fast: every action the owner takes shows its result within 200 ms, on any mailbox size, while sync runs, on any network.

- **Sync pays, the owner doesn't.** Syncing and refreshing an account is always slow, because the network is the bottleneck. So the lengthy, complicated and time-consuming work is done then, while data comes in: everything a screen will need is computed and stored as the data arrives, and whenever the owner needs the result it is already there, read at once.
- **A read costs one page.** A read's queries take their page from an index and stop; none scans the mail or sorts an unbounded set. What is derived from mail (conversations, counts, the people the owner writes to) is kept up to date by the write that changes it, never recomputed on a read.
- **The owner first.** The owner's reads and writes never wait behind sync or fetching ahead, and no background transaction holds the store for longer than a short bound.
- **Answer from what is held, then go to the network.** A command whose full answer needs a server answers at once from what is held; the rest follows as a broadcast.
- **Every optimization that helps is used:** parallel work, smart algorithms and indexes, fetching ahead, caching, batching, whatever helps in a given situation, as long as it costs no function and no security.
- **Measured, never guessed.** A slowness is found with figures and its fix proved with the same figures; the tests fail a read that grows with the mailbox.

## Commands, jobs and reads

- **A command is catalogued:** its name, its parameters (an undeclared one is refused, never dropped), its permission class, and whether it is a read.
- **A read** changes nothing the owner sees and asks nothing, and runs on the asking connection. Two kinds of read write all the same, below what the owner sees: `mail.read` on the owner's own connection (the app) keeps that the owner opened the messages, so their bodies are spared when room is made, while an agent's read, or any other client's, keeps nothing (an original answered or forwarded is kept as opened by the same rule); and the `sync.*` cues tell the engine's services to sync or lay out again, which changes nothing the owner sees until what they fetch comes in.
- **Everything else is a job:** the engine's record of one command a client submitted, with its progress streamed to the client. Sync and the outbox run in the engine's services, not as jobs.
- **Partial success is a result, not an error:** moving ten messages where two fail returns each outcome with its reason.
- **Cancellation is context cancellation.** It stops further work and does not roll back what was already written; every step is safe to run twice.
- **A failure has a code, not just a message**, and the code says whether another attempt is worth making.

## The gate

- **Every command has one permission class:** read, change, send, delete, accounts. It never depends on the parameters or on state, so an agent knows from the catalog what will be asked.
- **The class decides what happens:** run, ask the owner, or refuse, by the owner's standing rules (always, drafts only, never), which the engine holds. What a client says about itself never changes it: any program running as the owner can open the socket and claim to be anything.
- **Asking the owner** is a `confirm` sent only to an Outwright app the engine has verified from the operating system's facts about the peer process (on the Mac its audit token and code signature), otherwise a system alert with Allow and Deny. No answer is a no. The round-trip is in [`protocol.md`](protocol.md), "The ask round-trip".
- **The owner's connection** is the one the gate does not stand on: the in-process pipe a linked engine opens for its own app, and the socket connection of an Outwright app the operating system verified. Neither is ever made from what a client says: the pipe cannot be reached from outside the app, and the verification is the peer's code signature, which only Outwright's own apps carry (the CLI, the MCP server and the daemon are signed under other identifiers and never pass). What the gate must ask for its own reasons is answered there as the owner's choice. The app's own commands (`not_for_agents` in the catalog) are refused on every other connection, before anything of them runs.

## Sync and the queue of pending changes

- **Sync is the engine's alone.** A client is told through a broadcast; it never syncs.
- **Every change the owner or an agent makes goes into a durable queue of pending changes** (send, move, flag, delete, an event or contact edit), replayed against the server in order, each replay safe to make twice. The local store shows the change at once; the server catches up.
- **A restart re-enters the queue** before the engine accepts a connection.

### Each protocol used as it was designed

A mail protocol is a way to keep a copy of a mailbox in step, and the engine uses each one that way: it asks for many things at once, lets the server stream them, and keeps what the server sends. It never treats a protocol as a request and answer per message.

- **Two ways to sync mail.** JMAP (RFC 8620, RFC 8621) where the account's server offers it, IMAP everywhere else. Storage and the rest of the engine do not care which: both fill the same store. A server that offers both is synced over JMAP.
- **JMAP:** state-based. Each sync asks what changed since the state last seen (`Email/changes`, `Mailbox/changes`) and fetches what changed in batches; a message has one id across mailboxes; the server's push says when to ask.
- **IMAP:** a folder session. The engine selects a folder once and brings its list in step in it: new messages, flag changes (CONDSTORE and QRESYNC where offered), removed messages. A folder whose SELECT shows the same UIDVALIDITY, EXISTS and UIDNEXT as when a sync last ended holding all of its window (and the store still holds as many of it) had nothing added or removed since (RFC 3501: an expunge lowers EXISTS, a new message raises UIDNEXT), so its sync asks only for changed flags, never again which held messages are left or which are new: a server without QRESYNC would otherwise be asked about every held message on every sync. The folder on screen has its list and bodies first, then every other folder's list, then their bodies, a view of all mail (`\All`) last; the bodies the window holds are fetched ahead per folder, the messages on screen first, as the engine's lowest work, which anything the owner does or new mail takes the place of.
- **Sets, not single messages.** Every IMAP command that can name a set of messages does: one `UID FETCH` for many bodies, cut by the sizes already known into batches that each take a second or two, so the background is never long from giving way. Only a message too large for one batch is fetched in ranges.
- **Opening shows text first:** a message not held shows its text and allowed inline pictures as soon as they come, by its structure, held as parts; its attachments follow or come when asked for, and its whole message, the server's exact bytes, follows and replaces the parts. A body is never put together from parts. A conversation's messages not held are fetched together.
- **The store and the screens keep up:** the store takes one write at a time, in line behind its own write gate rather than SQLite's busy wait, so no write fails because another holds the lock: the owner's own work first (their actions, the folder on screen they asked to sync), then the rest of a change of theirs to many messages written after it answered (kept in the store as owed as it begins, so a pause or a crash leaves it to finish at the next run, never undone), then the rest in the order they came, the bodies fetched ahead last, in transactions short enough that the owner's writes wait at most for one; reads go on beside the writes. The broadcasts the background causes are joined per folder; what the owner does is written and told at once. Every thousand writes or so the store empties its write-ahead log, which reads going on without a pause would otherwise let grow without end.
- **What the server sent is kept.** A message's size, its header block, its keywords (every one, not only read and flagged), its structure as a list of attachments, and a whole small message that came with its headers are kept as they arrive and never asked for again. Encrypted or signed mail is fetched whole, since its check needs the exact bytes.
- **A sync mode per folder:** kept up to date, synced when opened, or not synced; fetching ahead holds the bodies of the folders kept up to date, and new mail is watched for in the folders the owner wants told of, together where the server can watch several (NOTIFY).
- **One mail, one body.** A mail the server keeps in several folders (one JMAP id, RFC 8474's `EMAILID`, Gmail's `X-GM-MSGID`) is fetched once and its body held for every copy. A server that gives no such id has no shared copies by the protocol, so each folder's message is its own.
- **A view is not more mail.** A folder RFC 6154 marks `\All` shows the mail of the other folders, so what it holds is fetched through the folder that holds it when the server says which; its own messages come last.

### Connections

The engine holds the connections to an account's servers, and every part of it that needs one borrows it from one place per account: the account's connection broker. Nothing opens a mail connection of its own.

- **Who borrows:** the owner's actions (opening a message or a folder, moving, sending, deleting, a Sync of the folder on screen, which is also the next to have the account's turn), search, watching for new mail (IDLE, or NOTIFY where offered), sync, and fetching ahead.
- **The owner never waits behind the engine's own work.** Each action the owner starts gets a connection of its own, so a second folder opened does not stop the first from loading, and one connection is always kept free for the owner. When the account's limit is reached, the owner's actions and the queue of their changes come first, then search, then watching, then sync, and fetching ahead last; a background user gives its connection back after its current command, and fetching ahead pauses while the owner downloads.
- **The queue borrows per change,** and never holds a mail connection while a message is uploaded for sending, so a large send holds up none of the owner's other changes. Work takes its connection before it waits for the account's turn, and the queue's run, which holds the turn, is served first and never waits for a connection that only work waiting for that turn could give back.
- **Waking and throttling:** after a wake the owner's connection opens first. A server that asks to wait (IMAP's `NO` or greeting `BYE` coded `UNAVAILABLE`, `LIMIT` or `INUSE`, RFC 5530; HTTP's 429 or 503) is waited out by the protocol client itself (`adapters/retry`), so every user of IMAP, JMAP, Graph, CalDAV, CardDAV and OAuth gets the same handling: one pause per IMAP server, shared by every connection and account on it, and per HTTP server and credential, so accounts on a provider's shared host (Graph's) are paused apart; as long as the server's Retry-After says (at least 1 second, at most an hour), else 1 second doubled for each round of asks up to 30 seconds (asks while a pause runs are one, and wait as its first did), each wait a random point between half of it and all of it, started over by any other answer, and forgotten once over and answered or an hour after it ended. The command is sent again at most six times, after which the server's answer is the caller's; a streamed IMAP command whose answer had begun to arrive, an HTTP request whose body cannot be sent again, and a POST or PATCH answered 503 (the server, or the one behind a gateway, may have taken it: a token exchange, a send) are never repeated; a call that ends during a wait gets the server's last answer, or, never sent, the server asking to wait in each protocol's terms (an HTTP 429), unless the caller itself ended it, which stays a cancel. A Graph call answered 503 is held as maybe done, so a send is never posted twice. Each ask is logged by protocol (IMAP, JMAP, Graph, DAV, OAuth), command, code and wait. Fetching ahead, stopped by a lost connection, starts again by itself after the same backoff. A server that refuses the account's mail sign-in is not asked again on a timer: the account is held, so the watch, the poll, the background passes, a wake's connections and its queue's replay ask it nothing, and fetching ahead waits, until the owner acts on the accounts (an edit, a password, a sign-in, a setup brought in) or a sync of the account signs in; the owner's own sync of it tries once. The hold is kept in memory. Accounts on one server fetch ahead one at a time, never while one gives way to its owner's work; Graph accounts fetch ahead each on its own.
- **A limit per account and device.** A server counts every connection an account has, from every device. Each engine keeps its own count well within that, and an engine linked in a phone app keeps a smaller one than the daemon; past it only while the owner's own work runs, by a bounded few, so a daemon and a phone behind one address stay within a server's per-address limit together.
- **Connections are kept and reused:** one that is open, signed in and has the folder selected is handed to the next user that needs that folder. Reconnecting, and waiting when the server asks for it, are the broker's, once, never each user's.
- **IMAP only.** JMAP and Graph speak HTTP, which has its own pooling; the same order of who comes first holds for their requests.

### The engine's work is visible

What sync, fetching ahead and search are doing is never hidden. The engine reports it per account (what it is working on, how far it has got, what it is waiting for and why) through the protocol, so every client can show it: the apps, the command line, and an agent through MCP. The same figures go to the log, so a slowness is read from what the engine measured, never guessed.

## Suspension

The daemon runs until it stops. An app whose system suspends and wakes it (as iOS does) holds the engine in one of three states, and the engine never holds a file lock while suspended, since a suspended app holding one on a shared file is killed:

- **Running:** commands run, sync and the queue run, and so does the store's upkeep.
- **Suspended:** no command runs (each waits), the store's upkeep stops between two of its groups, sync and the queue are stopped with their connections closed, running jobs are cancelled when their time is up (one waiting on the owner stays), the work the engine's parts run behind an answer (a look at what needs the owner's attention, a check of a server's software or of a key) is ended and waited for, and the store and the home's lock are let go: nothing runs on a closed store. The store is never swapped under a reader: suspended, it opens no connection (a use fails), and waking up lets it open them again. A submission the server took is recorded before. Waking up takes the lock and the store again, looks again at what a look the suspension cut short was for, lets the waiting commands go on and answers; sync starts behind that answer (each owner's connection, then each queue's replay, then the watch), so no command waits for a server, at a wake or at the engine's start.
- **A background pass while suspended:** each account's queue sent and the account brought in step until a deadline, then the files let go again; it says per account how much new mail came and whether it failed.

**The one-shot engine** serves commands but syncs and replays nothing. An app's extensions and background work (a notification arriving, a background refresh, a push renewal) open it beside no running engine (the home's lock refuses a second), bring the one account they are for in step to a deadline, read what they need through the protocol, and close it, every lock let go.

## The engine's side of the rules

The project's rules and the [overall architecture](../architecture.md) hold for the engine as written, in Go terms:

- **No panic on any input:** bounded sizes, bounded loops and recursion, checked arithmetic, no unchecked index. A recovered panic in a command is a failure of that command, never of the engine. Every reader of outside data has a fuzz test over arbitrary bytes, run by `make fuzz`, not by the unit tests.
- **Secrets** are never in the store, a file, a log, an error, the wire or a test fixture. Access tokens are never stored.
- **Secrets are bound to the home and the server.** A secret store that keeps homes apart (`platform.HomeSecrets`, the Mac's keychain) gives each home but the owner's own a store of its own: on the Mac the service `app.outwright.daemon.<first 16 hex digits of the SHA-256 of the home's canonical path>`, chosen in `compose` where the home is known. A home kept before that, whose secrets are under the shared service, moves its own there once, at its first start (`compose.moveHomeSecrets`, the store's `home_secrets` setting marking it done): what its store names (its accounts' passwords and refresh tokens, its calendar and push subscriptions' secrets, and the composition's, `Stores.Secrets`: its OpenPGP and S/MIME keys) is moved and leaves the shared service; what is one name in every home (the sealer's key, the relay device's secret, a setup's memory) is copied and stays. A home made since never reads the shared service. The owner's home keeps `app.outwright.daemon`, and the phone its one store (its home is its sandbox). An account's password or refresh token is kept as a versioned record of the secret with every host the account sends it to: IMAP, SMTP, CalDAV and CardDAV (JMAP is asked on the IMAP host) (`accounts.KeepSecret`), and given only while the account names those hosts (`accounts.ReadSecret`); otherwise it is missing, and the account asks for its password or a sign-in. A secret kept before the binding is bound to the account's hosts on its first read, and a version 1 record (IMAP and SMTP only) has its CalDAV and CardDAV hosts bound the same way. A DAV address found after the secret was kept is bound on first use only where the engine fills one in without asking (the account's domain or its mail hosts). The owner's own change of servers or DAV addresses (an edit, a confirmed address, servers taken from a setup file) takes the secret along (`accounts.Service.CarrySecrets`). The other secrets (calendar subscriptions, push, OpenPGP, S/MIME) name no server and are kept as they are.
- **CR, LF and NUL are stripped** from every header value and protocol line the engine writes.
- **Everything an agent receives that someone else wrote** is framed as untrusted content.

## Clients in the engine's module

- **The MCP server:** `outwright mcp` translates MCP to the protocol and holds nothing of its own. Its tools are shaped around what an agent does, not one per command: each tool is one job made of the commands that do it, of one fixed permission class, never calling a command of a stricter one, so an agent knows what a tool may do before calling it, and its answers fit what an agent can read. The open build has the read tools; the full build adds the acting tools while the owner has Plus. The gate on them is the engine's, not the MCP server's: a full daemon without Plus refuses every command but a read from any client but the owner's own apps (`plus_required`), so the CLI or a script gets no more than an agent. It reaches the daemon again when its connection ends, follows the MCP specification, and keeps every answer within a size budget a test holds.
- **The CLI:** the command line for the owner and their scripts. Its words and shapes are its own: it need not mirror a command's parameters.

## Settings, logs and the store

- **Settings are the owner's**, held by the engine in its store and changed through the settings control ([`protocol.md`](protocol.md)); a changed setting takes effect at the next call.
- **The log carries no mail content:** account ids, counts, durations, error codes, never an address, subject or body. It can be shared for support as it is, and it is the owner's alone.
- **The store's schema is versioned:** a store a newer build has migrated is refused, never opened by an older one.
- **A migration changes only the schema.** What it leaves the data to become (the conversations a list reads, the folders' unread counts, the people, which copy of a mail kept in several folders is shown) the store's upkeep does in the background, in groups the owner's writes go before, none of them while the owner is at work (every group waits until a second has gone by with no command run, but one goes on every five seconds all the same, so a client that never stops asking never starves it), each reading what it will change before it takes the write gate so it holds the store only to write, resuming where it stopped, and again when a change starts a fill anew (a folder whose kind changed); every read works at every stage, reading the messages themselves where the data is not there yet. After the fills, and after the body move and compaction, and whenever the mailbox has doubled since they were last kept (a new install's first thousand messages too, the writes of mail asking for the upkeep then), the upkeep brings SQLite's figures (`sqlite_stat1`) up to date: it reads each index in its order on a read connection, outside the write gate, and writes the figure SQLite's own `ANALYZE` would in a group of its own, since `ANALYZE` reads a whole index while it holds the writer; closing the store leaves them as they are. The one-shot engine never runs upkeep.
- **What search finds:** a message whose body fetching ahead brings is searchable once its body is here, indexed whole with one insert (an entry made at sync would have to be deleted then, and the index deletes securely, so a removed message leaves no word behind, at the cost of a seek through every one of its words' lists); a message kept without its body on purpose (outside the window, too large, refused by the server, fetching ahead off or held off) is indexed by what is stored by the next pass of fetching ahead, at its start and at its end; a server asking to wait leaves its mail on its way; a search on the server matches what it brings in by what is stored at once; Junk is never searched, and none of it is in the index.
- **Search reads a page.** How common a search's words are is read from FTS5's own vocabulary: words few messages hold are taken with their matches and sorted by date; words many hold walk the mail newest first, folder by folder through its date index, each message checked against the index until the page is full (words that each many messages hold but few together have their few matches read first and sorted, never a walk); the upkeep merges the index's segments into one, so a check seeks one b-tree. A short last word (three characters or fewer) starts so many words that the vocabulary can count them only by reading every match, so it is never read first: the mail is walked newest first and each group is checked by its own words, put in a scratch index in a database of the connection's own kept in memory (never a file) and matched there; only when a few pages of that walk fill no page are the other words' matches, or the vocabulary, read. With a sealer, the search's words are counted and matched in the index as without one, and beside them the few messages whose fingerprints hold a part of a word are read from the fingerprints' own index and checked word by word (each by the index or by its fingerprints): a search costs a page whether mail is kept encrypted or not. Suggestions are chosen among a bounded range of the vocabulary.
- **Calendars and contacts read a page too.** A range of occurrences is walked by start, each kind (all day, timed) on its own, from as far before the range as the longest occurrence laid out (kept by the layout), so a month reads that month; an event search walks the occurrences not ended by start and then the ended ones back from now, each event found left out of the next read, so one per event costs a page whatever repeats. The Contacts tab's list and a contact search are read in the order of the names shown from where the last page ended, the contacts of the people's addresses by their addresses, and the conflicts and queued changes by partial indexes. Their tables grow with the owner's events and contacts, never the mail, and their indexes are made by a migration.
- **A message row is small.** A message's raw body, its header block and its body kept encrypted live in a table of their own keyed by the message's id; the row keeps a mark that a body is held (its partial indexes tell fetching ahead and making room what is held and what is not), the body's length and whether it is kept encrypted, so a read of many rows never walks a body. Every write of a body moves its row first; the rows held from before are moved by the upkeep, newest first, in groups bounded by time and by bytes (a body larger than a group's bytes goes alone), each group's rows read before it takes the write gate so it holds the store only to write, pausing while the disk lacks room for four groups and a margin. Until a row has moved, a reader reads it from the row itself.
- **The message table is kept dense.** SQLite never packs a page whose rows grew smaller, so after the move the upkeep deletes the rows held from before and writes them back with their ids, a group at a time on a connection whose foreign keys are off and with the table's triggers made again in the same transaction, its rows and their index entries read before it takes the write gate: the deletes have SQLite merge the pages they empty, and nothing derived, no child row and no index name changes. The file is not shrunk; its free pages are used again.
- **A write is compiled once per transaction.** A write to `message` compiles every trigger on it into its statement, which costs more than the write, so a transaction prepares each statement it writes once and runs it again for every message it changes. The moves of an owner's change to many messages (a delete, a move) are made together in one statement, since SQLite keeps the pages a statement changes as they were (its statement journal) once per statement; and a message moved, nothing else of it changed, only moves its people's counts.
- **No checkpoint inside a write.** SQLite's own checkpoint, which runs inside the commit that passes a thousand pages, is off; the store checkpoints the log after a background write has let the write gate go, every thousand writes or once the log passes 4 MiB, and empties it while no write waits.
- **A fixed pool of connections,** each kept while idle with its page cache: eight of 16 MiB in the daemon, four of 4 MiB in a phone app, which closes them all when suspended. The writes have two of their own beside it (the write that holds the gate and a checkpoint), so the gate's holder never waits on reads holding every connection of the pool. No code of the store holds a connection while it takes another (its tests run on one connection, so one that did would wait for ever). Memory-mapped reads measured no faster and are off.
- **The diagnostics journal** keeps each sync and send of an account by its code, for a bounded time; its export is the app's diagnostics report, naming an account only by its number, fingerprint and provider.

## Testing

Everything is testable without a real server: commands against fake services, services against a fake store and fake adapters, adapters against in-process fake servers on loopback (`engine/fakes`), the protocol over an in-memory pipe with real marshaling. Synthetic mail with `example.org` addresses only; never a real mailbox.

- **A unit test** covers one package with everything outside it faked.
- **An integration test** covers one seam with everything inside the engine real and only servers and the secret store faked.
- **The MCP conformance and schema tests** run the server against the MCP specification's cases and golden schema files, the open build's and the full build's.
- **The protocol document's tests** hold `protocol.md`'s command tables to the open and the full catalog.
- **End-to-end tests** run the built daemon, through the built CLI and an MCP client, against real test servers; each suite's functional twin runs the same steps against the fakes with the unit tests.

A fault is tested at the lowest lane that can hold it. A new seam arrives with its integration test.
