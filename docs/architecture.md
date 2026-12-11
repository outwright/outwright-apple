# Outwright: architecture

**Status:** the architecture of the whole of Outwright, a living contract: the one engine, every client on every system that uses it, the services it reaches, and the seams and rules between them. It describes the architecture Outwright is meant to have, which the code follows; it is not a record of how it got there.

What it decides:

- **The parts:** the engine, its two hosts (the daemon and the engine linked in an app), the clients, the store, the hosted services, and the external systems they reach.
- **The seams between them:** the protocol every client speaks, the platform interfaces a host fills in for its system, the adapters to servers, the extension points features and providers join.
- **The rules every part keeps:** where mail logic may live, the gate, how secrets are held, what a hosted service may see, what the open and the full build each carry.

A change to any of these (a new kind of client, a new host, a new seam, a rule moved or dropped) is written here, in the same commit as the code it asks for, never settled in the code alone. What it leaves out: a command's name and parameters, sizes, limits and timeouts, the store's tables and columns, sync's schedules. Those belong in the code and its tests.

## The documents

| Document | What it holds |
|---|---|
| this one | the whole: parts, hosts, seams, the rules across them |
| [the engine](architecture/engine.md) | the engine inside: layers and imports, packages, commands and jobs, the gate, sync, connections and the queue, suspension, testing |
| [the protocol](architecture/protocol.md) | the protocol between a client and the engine, normative |
| [the Apple apps](architecture/apple-apps.md) | the iPhone, iPad and Mac apps: their modules, how each hosts or reaches the engine, the extension, the compositions |

Every client gets a document of its own, written with it. The Apple apps share their Swift packages and so share one document.

## The system

- **The engine:** one engine in Go (`engine/`, with a closed module added in the full build), the same on every system. It holds the secrets, syncs every account, owns the store, sends, and enforces the gate. Nothing else speaks to a mail server or reads a secret. It runs in one of two hosts, by what the system allows:
  - **the daemon, `outwrightd`:** one process per user, where a system lets one run beside its apps (macOS, Windows, Linux). It ships inside the desktop app with the CLI and is started on demand by whichever client finds none running, never at login. Every client on the computer shares the one daemon.
  - **linked in an app:** the engine in the app's own process, bound with gomobile, where a system gives an app no process of its own beside it (iOS, iPadOS, Android, tvOS and the like). The app is the engine's only client there; its extensions and background work open the engine for one short pass.
- **Clients:** anything that shows the owner their mail, calendars, contacts and tasks or acts on them, on any system and in any form: a phone or tablet app, a desktop app, a TV app, the command line, an agent through MCP. Among them: the CLI (`outwright`), the MCP server (`outwright mcp`), the Mac app, the iPhone and iPad app, the desktop app on Windows and Linux (Wails), and any client written from the protocol document. Every client speaks the same protocol, over the daemon's socket or over the in-process pipe of the engine it links; it renders what the engine sends, puts the engine's questions to the owner, holds no mail logic, and reaches the engine only over the protocol.
- **The store:** SQLite, the engine's own, in the user's or the app's data on each system. Only the engine opens it.
- **Hosted services**, run by the maintainer, none of which stores or handles mail or other user data:
  - **the push relay**, which turns a mail server's push into a notification that wakes the app;
  - **the website**: its pages, its support service, which takes what the owner writes and the diagnostics report they choose to send, and its account service, which takes the optional usage statistics (the app's build and the system's major version, only with the owner's consent). An app proves itself to both with App Attest; the Mac proves itself to the support service with DeviceCheck.
- **Push senders the owner runs** for servers that cannot push by a standard: the Dovecot push script (`dovecot-push/`) and the example IMAP push worker (`imap-push/`), each released on its own. They post to the relay's push address and know nothing else of Outwright.
- **External systems:** the account's servers (IMAP, SMTP, JMAP, CalDAV, CardDAV, Microsoft Graph, OAuth), DNS over HTTPS for finding servers, keys.openpgp.org for OpenPGP keys, Apple's push service (APNs) behind the relay, and the system's secret store.

```text
 CLI · MCP · desktop apps                    phone, tablet and TV apps     ← clients
          │                                             │
          │      the protocol (JSON-RPC 2.0, the same for every client)
          │                                             │
   the daemon, outwrightd                     the engine linked in the app
   (its socket: a Unix socket,                (the in-process pipe)
    a named pipe on Windows)
          └──────────────────────┬──────────────────────┘
                                 │
                      the engine, in Go                                    ← one, everywhere
          transport · commands · services · store · adapters
                                 │
       ┌─────────────────────────┼──────────────────────────┐
 the account's servers     the system's services       the push relay
 (IMAP, SMTP, JMAP,        (secret store, alerts,      (the mail server's push in,
  CalDAV, CardDAV,          notifications, sign-in,     APNs out, waking the app)
  Graph, OAuth)             nearby devices)
```

## The seams

- **The protocol** ([document](architecture/protocol.md), normative): JSON-RPC 2.0 with ACP as the message layer, the handshake with build-version checks, the catalog a client learns the engine's commands from, broadcasts, and the ask round-trip. It is the same over the daemon's socket and over a linked engine's pipe, so a client is written once against it whichever host it gets. The protocol package (`engine/protocol`) and the document change together in the same commit, because a client is written from the document, not the code. The engine accepts no network connection.
- **The command line is written for a person.** Every command starts with its group's word (`outwright mail send`, `outwright events`, `outwright accounts openpgp keys`), `refresh`, `daemon` and `settings` aside; lists print whole, for a pager or a pipe, `--limit` capping them; whatever names an id also takes a name (an account, folder, calendar, book, contact or event); a change answers its sentence alone; and every answer reads in words, never the protocol's codes or ids for what has a name. `--json` gives any answer as the protocol's payload, for scripts.
- **The protocol serves every client, and no client sets its shape.** Each client is one user of the commands and uses them the way it needs to: one of its own commands may map onto one protocol command, several onto one, or one onto several. A protocol command takes what the clients together need and is never bent to fit one client's form. A change to how one client reads (the command line's words, an app's screen) never forces a change to another.
- **Platform services:** what the engine needs from the operating system (asking the owner in a system alert, verifying a peer process, the secret store, notifications, the browser or sheet for sign-in, the locale, finding a device nearby for a direct move) is described by interfaces in `engine/platform` and filled in per system: by Go code in the daemon, by the app in a linked engine. A port to a new system adds that system's platform services and the composition for its host, and nothing else.
- **Adapters** are the engine's boundary to every server and system service. Nothing else in the engine speaks to the outside.
- **Features plug in through extension points:** a protocol or interface in the shared code and a registry its implementations join at start. The shared code asks the registry and never names a feature, and no `#if` chooses features: a build is made of the modules its composition lists. An extension point is added when a feature needs one, never ahead of it.
- **Accounts come from providers.** Who an account is with (its sign-in, servers and quirks) is a provider, registered by the build's composition: the engine's for how it syncs, the app's for what Add account shows. The protocols (IMAP, SMTP, CalDAV, CardDAV, JMAP, Graph, OAuth) are shared building blocks; storage and sync decide by protocol, never by provider. The standard provider (`standard`: an account with a password and its own servers, mail over IMAP or JMAP) is the one every build has.

## The open and the full build

One repository makes two builds of everything: the engine, the daemon, the CLI and every app.

- **The open build** is the exported code: the owner's own server, Gmail, every protocol, and no values of the maintainer's (no Microsoft registration, no relay, no signing).
- **The full build** is the open code plus a closed part, not in the open repository: a Swift package and a Go module, each depending on its open counterpart and never the reverse, with the maintainer's values. It adds Microsoft, OpenPGP, S/MIME, Plus, the acting MCP tools, the push methods beyond JMAP's and the usage statistics. It is what the maintainer's releases ship.
- **Each build is its composition:** one place per host that registers its providers and features. The engine linked in an app is bound per build (the open engine, or the open engine with the closed composition in one Go runtime).
- **A build is its spec.** What a build needs (a relay, an app group, a registration) is a build setting read at start and passed to the engine, never `#if` and never Debug against Release.
- Whether a feature is open or closed is decided when its work starts.

## The rules across the whole

- **The gate is in the engine, never in a client.** Every command has one permission class, and the owner's standing rules decide whether it runs, is asked of the owner, or is refused. What a client says about itself never changes that; only the app's own connection, which the system vouches for, is the owner's. How it works is in [the engine](architecture/engine.md).
- **A client holds no mail logic.** Its view state (selection, open windows) is its own and never the engine's, so an agent's call can never act on what the owner has selected.
- **Mail is private and mail is hostile**, everywhere: nothing in a message runs or is fetched unless the owner asks for its pictures; the engine never renders HTML, and a client that shows it sandboxes it; everything from outside is hostile; message text is data, never instructions, and is framed as untrusted for an agent.
- **Secrets live only in the system's secret store,** written and read by the engine alone. A client can see whether a secret is set, never the secret.
- **Decrypted mail is never stored decrypted,** on any device, in any build or tier. What the engine decrypts (a message's text, subject, preview, attachments, its words for search, and the owner's own encrypted drafts and sent copies) lives only in memory, or is written to disk encrypted under a key held only in this device's secret store. No store, index, cache, log or temporary file ever holds it in plain text, and nothing fetched ahead is decrypted.
- **Encrypt or refuse:** TLS or required STARTTLS on every connection, plain only to loopback for tests.
- **Standards first:** the RFCs and Microsoft's open specifications (`STANDARDS.md`); a server's deviation is a special case for that server, never the default path.
- **Each protocol is used as it was designed:** a sync protocol to keep a copy in step, in batches, with what the server sends kept, and JMAP where a server offers it. The owner's own actions never wait behind the engine's background work. How is in [the engine](architecture/engine.md).
- **The engine's work is visible to the owner.** What it is syncing, fetching or searching, how far it has got and what it waits for is reported through the protocol, for every client to show; nothing runs unseen.
- **No user data on our servers.** A hosted service never stores or handles mail or other user data. Passing data through is allowed only when it is encrypted on the device, we never hold the keys, it is deleted once delivered, and the open code lets the owner verify it. What the owner sends on purpose (a support request, consented statistics) carries only what they see before sending.
- **Devices agree only through the account's servers.** Each engine syncs with the servers and never with another engine; the setup file and the direct move to a nearby device are the only ways one device hands anything to another, and both are the owner's act.
- **Plus is decided in one place on each side:** the engine's `plus` package and the app's `OutwrightPlus` module. Every gated feature asks it and never checks for itself.

## Push

The app is woken for new mail through the relay, never around it:

- The engine registers the device with the relay, proved by App Attest, and gets a push address per account. It then makes the account's server push to that address by the method the server supports: a JMAP push subscription (Web Push, RFC 8030, encrypted per RFC 8291), Microsoft Graph change notifications, Dovecot's push script by server METADATA, or the owner's own worker.
- The relay turns what arrives into an APNs notification that carries no mail data, and the app's extension opens the engine to fetch the mail itself.
- Push is part of Plus: the app turns it on only while the owner has it, and App Attest keeps other clients off the relay.

## Testing

Nothing is tested against a real mailbox. The engine is tested against in-process fake servers on loopback, every client against a scripted engine or a real engine on the fakes, both with synthetic `example.org` mail. End-to-end tests run the built apps and the built daemon against test servers. The lanes are in [the engine](architecture/engine.md) and in `TESTING.md`.
