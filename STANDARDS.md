# Standards

What Outwright speaks, and by which specification. Everything is written from the public
specs; anything not listed here is not supported yet.

## Finding the servers

From the address alone, by the DNS standards. DNS is asked over HTTPS (Cloudflare), and only
the address's own domain is looked up.

| Spec | What Outwright does |
|---|---|
| RFC 6186, RFC 8314 | IMAP from `_imaps._tcp.<domain>`; submission from `_submissions._tcp.<domain>` (implicit TLS), else `_submission._tcp.<domain>` (STARTTLS). With no record: `imap.<domain>:993` and `smtp.<domain>:465`, both implicit TLS. Plain `_imap._tcp` is never used. |
| RFC 6764 | Calendars and contacts: the target of `_caldavs._tcp.<domain>` or `_carddavs._tcp.<domain>`, else the domain, else the IMAP host, each asked at `/.well-known/caldav` or `/.well-known/carddav` without credentials. |
| RFC 2782 | SRV records: the lowest priority wins; a target of `.` means the service is not offered. |

A server outside the address's domain (a hosting company's, or someone who took over the
records) is shown to the owner before a password goes there.

Not read: RFC 6764's TXT `path=` records, Mozilla's autoconfig XML, Microsoft's Autodiscover.

## Sign-in to the owner's own server

Where the owner's own server offers it, an account signs in in the system browser instead of with a password, and keeps only a refresh token, on this device alone.

| Spec | What Outwright does |
|---|---|
| draft-ietf-mailmaint-oauth-public-06 | The profile followed: the offer is found without credentials from the servers already found for the address, and asks for the scope `urn:ietf:params:oauth:scope:mail`, plus `…:calendars` and `…:contacts` where the account has that side and the server lists them, and `offline_access` where listed; `prompt=consent` and the typed address as `login_hint`. The token answer's `username` becomes the account's user name, and signing in again as another is refused. A token goes only to the resources the server's metadata names within the registrable domain (Public Suffix List) of the endpoint asked (§ 3.6), and to a host outside the address's domain only after the owner's yes. The refresh token never leaves the device: the setup file carries the account without it, and the receiving device signs in once. |
| RFC 6749 | The authorization code grant and the refresh token grant, as a public client with no secret. Every metadata, registration and token answer is read up to 64 KiB, over `https` only, with no redirect followed. A refused refresh (`invalid_grant`) asks the owner to sign in again. |
| RFC 7636 | PKCE with `S256` on every sign-in; a server whose metadata does not list `S256` in `code_challenge_methods_supported` is no offer. |
| RFC 8252 | The sign-in page opens in the system browser (the sign-in sheet on the phone) and comes back to a listener on `http://127.0.0.1/` on any port. |
| RFC 9728 | Protected-resource metadata: one request without credentials to the JMAP session (`/.well-known/jmap` on the IMAP host), else the CalDAV, else the CardDAV address; a 401's `WWW-Authenticate: Bearer resource_metadata` names the metadata, else its well-known URL is read. Its `resource` must equal the URL asked; `authorization_servers` names the issuer. |
| RFC 8414 | The authorization server's metadata from `/.well-known/oauth-authorization-server` inserted between the issuer's host and path, else `/.well-known/openid-configuration` after it; `issuer` must equal the issuer named, exactly. It needs an authorization and a token endpoint and a way for the app to name itself (below); anything less, or any failure, is no offer, and Add account shows the password form. |
| RFC 7591 | Dynamic registration wherever the server offers a `registration_endpoint`, with no initial access token: `client_name` Outwright, the loopback redirect, the grants `authorization_code` and `refresh_token`, `token_endpoint_auth_method` `none`. The client id is kept per account (two accounts on one server each register); `invalid_client` on a renewal drops it, and the owner signs in again, registering anew. |
| RFC 8628 | The device authorization grant, for an own server's OAuth account brought to a new device by a pairing: the account carries no refresh token (draft-ietf-mailmaint-oauth-public § 3.10: each device obtains its own authorization, a refresh token never shared), so the new device registers its own client (the grants `authorization_code`, `refresh_token` and `urn:ietf:params:oauth:grant-type:device_code`), asks the server's `device_authorization_endpoint` for a code, and the device it paired with opens the approval page for the owner. It polls at the server's `interval` (5 seconds when none), five seconds more after each `slow_down`, until approved, `access_denied` or `expired_token` (at most 30 minutes). Offered only when the metadata lists the grant type and the endpoint; else the owner signs in on the new device. The profile draft says nothing of this grant; its registration requirements are kept. |
| draft-ietf-oauth-client-id-metadata-document-03 | Only where the server offers no registration, its metadata says `client_id_metadata_document_supported`, and the build names a client document as its client id; the open-source build names none. |
| RFC 7628 | OAUTHBEARER for IMAP and SMTP, with the host and port signed in to. For a server whose JMAP and DAV addresses name no metadata, and only in Add account or a sign-in the owner starts, an IMAP server that lists `AUTH=OAUTHBEARER` is sent one meaningless token: its failure answer's `openid-configuration` names the issuer. |
| RFC 8707 | One `resource` parameter per endpoint the token is for: the JMAP and DAV URLs, and the bare IMAP and SMTP host names. A server that ignores them still works. |
| RFC 9207 | The authorization response's `iss`, where present, must be the issuer exactly, and is required when the metadata says `authorization_response_iss_parameter_supported`. |

## Transport

| Spec | What Outwright does |
|---|---|
| RFC 8314 | Implicit TLS preferred, for IMAP (993) and submission (465). |
| RFC 3207, RFC 3501 › STARTTLS | STARTTLS when the account asks for it, and then required: a server that does not offer it gets no credentials. |

## Mail: IMAP

| Spec | What Outwright does |
|---|---|
| RFC 3501 | IMAP4rev1; sign-in with LOGIN (refused when the server says LOGINDISABLED). |
| RFC 3501 › 5.1.3 | Folder names in modified UTF-7. |
| RFC 3501 › 6.3.3–6.3.7 | The owner's folders made, renamed, moved and deleted (CREATE, RENAME, DELETE), deepest first, and kept subscribed (SUBSCRIBE, UNSUBSCRIBE). |
| RFC 3501 › 6.3.9 | LSUB: which folders are subscribed, so a rename carries their subscriptions along. |
| RFC 3501 › 6.3.10 | STATUS: how many messages a folder holds, told before it is deleted. |
| RFC 2342 | NAMESPACE: where the owner's folders live and their separator. |
| RFC 6154 | SPECIAL-USE: which folder is Drafts, Sent, Trash, Junk; by name when the flags are missing. `\All` is a view of the other folders' mail: a message in it is fetched through the folder that holds it, where the server says which (an id across folders, below). `\Flagged` and `\Important` are ordinary folders, except on Gmail (below). |
| RFC 8474 | OBJECTID: a message's `EMAILID`, so one mail kept in two folders is shown once in conversations and search, and its body is fetched once and held for every copy. |
| Gmail's IMAP extensions (`X-GM-EXT-1`) | Gmail only, by its capability: `X-GM-MSGID` in place of `EMAILID`; only the special-use flags say what a folder is for (a label named Archive is a label); All Mail (`\All`) is the archive, so archiving moves a mail there and takes only its Inbox label away; Starred and Important are not shown as folders (a star is the `\Flagged` flag); a sent mail is not appended to Sent Mail, since Gmail files it there itself. |
| RFC 5161 | ENABLE, to turn on QRESYNC or CONDSTORE. |
| RFC 7162 | CONDSTORE and QRESYNC: folders synced by mod-sequence, expunges learnt with VANISHED. |
| RFC 6851 | MOVE; without it, COPY, `\Deleted` and (with UIDPLUS) UID EXPUNGE. |
| RFC 5788 | The IMAP and JMAP keywords registry: Report junk sets `$Junk`, Report phishing `$Junk` and `$Phishing`, Not junk `$NotJunk`, each clearing the opposite, where the folder's PERMANENTFLAGS keeps them. A message carrying `$Phishing` (in any case) shows a warning, as the registry asks. |
| RFC 4315 | UIDPLUS: APPENDUID, COPYUID and UID EXPUNGE. |
| RFC 2177 | IDLE on the Inbox, on a connection of its own, where the server does not offer NOTIFY. |
| RFC 5465 | NOTIFY: one connection watching every folder for new mail, where offered; without it, the Inbox by IDLE and the other folders the owner wants alerts for polled. |
| RFC 3501 › 6.4.5, 6.4.8 | UID FETCH by sets: headers and bodies of many messages in one command, cut into batches by their `RFC822.SIZE`, stored in small groups as they arrive. The size, `BODYSTRUCTURE` and a whole small message that came with the headers are kept, never asked for again. |
| RFC 4978 | COMPRESS=DEFLATE: the connection compressed, where offered. |
| RFC 4731 | ESEARCH: search answers as UID ranges, and a count without the list. |
| RFC 3516 | BINARY: attachments decoded by the server, where offered. |
| RFC 5530 | `[ALREADYEXISTS]`: creating a folder that exists is no failure; `[NONEXISTENT]`: deleting one already gone is none either. |

## Mail: blocked senders

Block sender files a sender's later mail into Junk on the server where it can, else the engine moves it as it syncs.

| Spec | What Outwright does |
|---|---|
| RFC 5228 | Sieve: one rule, `if address :is :all "from" [...] { fileinto ...; stop; }`, first in the account's active script between two marker comments; the rest of the owner's script is kept byte for byte, and a script of its own (`outwright`) is made and activated only where none is active. A webmail filter editor that rewrites the script may drop the marked region; Outwright writes it back on its next flush. |
| RFC 8579 | `fileinto :specialuse "\\Junk"`, where the server lists `special-use`; else the Junk folder's name. |
| RFC 5804 | ManageSieve on the IMAP host's port 4190, STARTTLS required, SASL PLAIN (inside TLS) or XOAUTH2; CHECKSCRIPT before PUTSCRIPT, and the script read again right before it, merged again when another client changed it meanwhile. A host that refuses the port, or stays silent three times, gets the engine's moving instead. |
| RFC 9661 | JMAP for Sieve Scripts, where the JMAP session offers it: the same script through `SieveScript/set` with `ifInState`. |
| Microsoft Graph `messageRule` | One Inbox rule, `Outwright blocked senders`, at sequence 1, moving mail from the blocked addresses to the Junk folder by its id (written once the account's folders are synced); the owner's own rules are never renumbered, so one of theirs at the same sequence is ordered by Exchange. It needs the `MailboxSettings.ReadWrite` consent, and an account without it gets the engine's moving. |

Automatic replies are kept on the server: a vacation rule in the same script where it has Sieve, else JMAP's or Graph's own setting.

| Spec | What Outwright does |
|---|---|
| RFC 5230 | Sieve `vacation` with `:days` (7, or the period's days), `:from` the account's address, `:addresses` all its addresses and `:handle "outwright"`, in a region of its own after the blocked senders' rule, between marker comments. A `vacation` of another app's in the script (outside comments, strings and `if false`) is left alone: Outwright's own is taken out beside it, never doubled. |
| RFC 5260, RFC 5231 | A period as `currentdate :zone "+0000" :value "ge"` and `"lt"` on `iso8601`, in UTC, where the server lists `date` and `relational`; elsewhere no period is offered. |
| RFC 8621 › 8 | `VacationResponse` (`isEnabled`, `fromDate`, `toDate`, `textBody`), only on a JMAP server without Sieve: a server such as Stalwart runs it as a script of its own that replaces the owner's active one. One turned on there by another app is shown, never changed. |
| Microsoft Graph `automaticRepliesSetting` | `status`, `externalAudience`, the two messages and the scheduled times (written in UTC) through `mailboxSettings`, with the `MailboxSettings.ReadWrite` consent; a message is written as escaped text with `<br>` per line, and one the owner did not change is not written back. |

## Mail: JMAP

A server that offers JMAP is synced over it, not over IMAP; sending stays SMTP submission.

| Spec | What Outwright does |
|---|---|
| RFC 8620 | The JMAP session from `/.well-known/jmap`; requests batched, several method calls in one; changes by state (`/changes`), never by listing everything again. |
| RFC 8621 › 2 | Mailboxes: `Mailbox/get` and `Mailbox/changes`; each mailbox's role says what it is for. |
| RFC 8621 › 4 | Emails: `Email/changes` and batched `Email/get`, the raw message downloaded by its `blobId` (text body values only to show an open first), within the session's limits; one `Email` id for a mail in several mailboxes, so it is held once; read, flagged and moved by `Email/set`. |
| RFC 8621 › 4.8, RFC 8620 › 6 | `Email/import` with a blob uploaded: a saved draft, and the copy of a sent mail filed in Sent. |
| RFC 8621 › 2.5 | `Mailbox/set`: the owner's folders made, renamed, moved and deleted. |
| RFC 8620 › 7.3 | The event source: watching for changes while the engine runs, as IDLE does for IMAP. |
| RFC 8620 › 7.2 | Push: a push subscription through the relay wakes a suspended app to ask for changes (below). |

## Mail: sending

| Spec | What Outwright does |
|---|---|
| RFC 5321 | Submission of one message per session. Adding a sender address asks the server with `MAIL FROM` and `RCPT TO`, then `RSET`, so nothing is sent. |
| RFC 4954 | AUTH PLAIN, else AUTH LOGIN. |
| RFC 6409 | Message submission on 587 (STARTTLS) or 465 (implicit TLS, RFC 8314). |
| RFC 5890, RFC 3492 | A domain with non-ASCII characters goes as its A-labels (`xn--`, Punycode), in the envelope and the headers. |
| RFC 6531, RFC 6532 | SMTPUTF8: a message with non-ASCII characters before an address's `@` (in the envelope or a header) goes with `SMTPUTF8` where the server offers it, and is refused before sending where it does not. |

## Mail: messages

| Spec | What Outwright does |
|---|---|
| RFC 5322 | Headers, address lists (groups flattened), dates; lines kept under 998 octets. CR, LF and NUL are stripped from every header value written. |
| RFC 2045, RFC 2046 | MIME: multipart reading; outgoing text as quoted-printable, attachments as base64, text with HTML as `multipart/alternative`. |
| RFC 2047 | Encoded words in headers, read and written. |
| RFC 2231 | Parameter continuations and charsets, such as non-ASCII attachment names. |
| IANA charsets | Every charset Go's `golang.org/x/text` knows by its IANA name or WHATWG label; text in another reads as UTF-8 when it is valid UTF-8, else as Latin-1, so it is never refused for its charset. |
| RFC 5322 › 3.6.4 | Threads from References and In-Reply-To, else a reply's subject. |

## Mail: leaving a list

Unsubscribe, only when the owner taps it and confirms.

| Spec | What Outwright does |
|---|---|
| RFC 2369 | `List-Unsubscribe`: its first eight angle-bracketed URIs; `https` and `mailto` only, none with credentials. A `mailto` leaves by a message from the account the list mail came to, to its first address alone, with its subject and body and no other field. An `https` page opens in the browser. |
| RFC 8058 | One-click: a POST of `List-Unsubscribe=One-Click` to the `https` URI, no redirect followed, only when `List-Unsubscribe-Post` says so, each of the two headers comes once (DKIM signs the bottom-most of a repeated field, RFC 6376 › 5.4.2), and the owner's server vouches (RFC 8601) for a DKIM pass of a signature whose `h=` signs both headers, tied by `header.b`, else by `header.d` when one signature alone has that domain. Never to this computer, a private or shared network (also behind NAT64); never over Graph. |
| RFC 6068 | `mailto` URIs: the address, `subject` and `body`. |
| RFC 2919 | `List-Id`: the list's name, and the key a list left is kept by. |
| RFC 6376 › 3.5 | `DKIM-Signature`'s `d=`, `b=` and `h=` are read to tie a vouched result to its signature; the signature is not verified here. |

## Calendars

| Spec | What Outwright does |
|---|---|
| RFC 5545 | iCalendar events, read and written; RRULE expansion (SECONDLY and MINUTELY refused). Show as is TRANSP, with the vendor property `X-MICROSOFT-CDO-BUSYSTATUS` for tentative and away; Private is `CLASS:PRIVATE`. A published calendar (one file) subscribed to, read-only. |
| RFC 7529 | RSCALE and SKIP in recurrence rules. |
| RFC 4791 | CalDAV: calendar-query, multiget, writes with preconditions. |
| RFC 6578 | WebDAV sync-collection, for calendars and address books. |
| RFC 4918 | WebDAV multistatus. |
| RFC 9110 › 10.2.2 | A new event or contact kept where the server's `Location` says, when the server keeps it under a name of its own (Google's CardDAV). Google's CalDAV keeps a new event under its whole UID and says nothing, so Outwright names it so there from the start. |
| RFC 6638 | CalDAV scheduling: `calendar-auto-schedule`, `Schedule-Tag`, `Schedule-Reply`, `SCHEDULE-AGENT`. A server that says it schedules sends the owner's answer; the app mails it when the server does not schedule, or the copy's ORGANIZER says `SCHEDULE-AGENT=CLIENT` (set when an answer goes without a response). The owner's own meetings likewise: the app mails their invitations and cancellations to the guests the server does not schedule for. The organiser's update or cancellation that came by mail is written to the owner's copy (› 3.2.2.2); a server that refuses it (› 3.2.2.1) keeps its copy and the phone shows the update. |
| RFC 7986 › 5.11 | `CONFERENCE`: the first for video or audio, else the first that is an `https` link, is the event's Join. Google's `X-GOOGLE-CONFERENCE` and Teams' `X-MICROSOFT-SKYPETEAMSMEETINGURL` are read where there is none, and Graph's `onlineMeeting.joinUrl` for a Microsoft account. Kept as they came when the owner edits the event. |
| RFC 5546 | iTIP: REQUEST, ADD, CANCEL, REPLY, COUNTER and DECLINECOUNTER are acted on; any other method is an ordinary attachment. A REPLY carries the owner's comment as COMMENT. A proposal of a new time is a COUNTER (§ 3.2.7) mailed with the answer, taken only from a guest of the owner's meeting; its refusal a DECLINECOUNTER (§ 3.2.8), taken only from the organiser. A forward mails the organiser's REQUEST on unchanged (§ 3.2.2.6), and the answer of someone it reached adds them to the owner's meeting (§ 3.2.3). Outlook's `X-MICROSOFT-DISALLOW-COUNTER` turns proposals off. |
| RFC 6047 | iMIP: invitations read from mail and answers sent as mail; where the server does not schedule, the owner's invitations and cancellations sent as mail and guests' answers by mail written to the owner's meeting. COUNTER, DECLINECOUNTER and forwards always go as mail, as a scheduling server (RFC 6638) takes none of them. |
| Microsoft Graph event `proposedNewTime`, `allowNewTimeProposals`, `forward` | Over Graph a proposal of a new time is the answer's `proposedNewTime` (in UTC), a guest's is read from their attendee on the organiser's event, `allowNewTimeProposals` false turns proposals off, and a forward is the event's `forward` action, which tells the organiser. |
| RFC 9110 › 13 | Subscribed calendars: fetched with `If-None-Match` / `If-Modified-Since` when the last answer gave an ETag or Last-Modified; 304 keeps what is held. |
| `webcal` (IANA provisional URI scheme) | A pasted `webcal://` address is read as `https://`. |
| Unicode CLDR `windowsZones` | Windows time zone names (as Outlook and Exchange write them) mapped to IANA zones. |

## Contacts

| Spec | What Outwright does |
|---|---|
| RFC 6352 | CardDAV: sync-collection, else the CalendarServer `getctag` and ETags. |
| RFC 6350, RFC 2426 | vCard 4.0 and 3.0, read and written in the version they came in. |
| RFC 6868 | Caret escapes in parameter values. |

## Push

| Spec | What Outwright does |
|---|---|
| RFC 8620 › 7.2, RFC 8621 | JMAP push subscriptions of type `EmailDelivery`, through Outwright's push relay. The session comes from `/.well-known/jmap`. |
| RFC 8621 › 6 | JMAP `Identity/get` on the session's primary submission account, offering the addresses a JMAP server lists when the owner adds a sender address; each is still checked with the SMTP server. |
| RFC 8291, RFC 8188 | Web Push message encryption (`aes128gcm`), decrypted on the phone. |

## Setup file

The file that carries the owner's accounts and keys between devices, and the direct transfer between two devices at hand.

| Spec | What Outwright does |
|---|---|
| RFC 9580 | The file is one OpenPGP message encrypted with a passphrase: a version 6 SKESK packet (§5.3.2) and a version 2 SEIPD packet (§5.13.2), AES-256 with GCM, holding a Literal Data packet. Keys inside it are armored transferable keys (§6, §10). |
| RFC 9106 | Argon2id, the string-to-key of the SKESK packet (3 passes, 4 lanes, 64 MiB; a file's own parameters are read, within limits). |
| RFC 7693 | BLAKE2b, which Argon2 is built on. |
| RFC 5869 | HKDF with SHA-256: the key that wraps the session key, and the message keys. |
| Noise Protocol Framework, revision 34 | The direct transfer: `Noise_NNpsk0_25519_ChaChaPoly_SHA256`, keyed by the secret in the pairing code, with the code as its prologue. |
| RFC 7748 | X25519, the Noise handshake's key agreement. |
| RFC 8439 | ChaCha20-Poly1305, which seals each message of the direct transfer. |
| RFC 2104 | HMAC (with SHA-256), inside the Noise handshake's HKDF. |
| RFC 6763 | DNS-SD: the device that shows the pairing code advertises `_outwright-setup._tcp` under the code's service name, and the scanning device browses for it. |
| RFC 4648 | Base64, for a part's content inside the bundle. |
| EFF large word list | The six-word passphrase is chosen from it (CC BY 3.0 US, credited in Settings › Licences). |

## Keys shared between the owner's devices

| Spec | What Outwright does |
|---|---|
| FIPS 203 | ML-KEM-1024, with X25519 (RFC 7748) as a hybrid: a shared key boxed to each device and to the security sheet (in the App Store app). |
| RFC 9980 | Section 4.2's composite wrapping of that key: SHA3-256 over both shared secrets, then AES-256 key wrap. |
| RFC 3394 | AES key wrap. |
| FIPS 204 | ML-DSA-87, beside a P-256 ECDSA signature, both required, on every change of which devices and sheet open it. |

## Pictures from senders

Mail's pictures are fetched only when the owner asks, for a message or always for a sender or a
domain; the list is kept by its keys, so a domain written two ways is one.

| Spec | What Outwright does |
|---|---|
| RFC 5891, RFC 5892, RFC 5893, UTS 46 | A domain on the list is kept as its A-labels (`xn--`), its case mapped as UTS 46's lookup maps it; one IDNA refuses, or that needs a zero-width joiner or non-joiner, is refused. |
| UTS 39 › 5.1 | A domain is shown in Unicode unless a label mixes scripts, Han with Hiragana and Katakana, with Hangul or with Bopomofo counting as one (the augmented script sets); else as its A-labels. |
| Public Suffix List | A public suffix (`co.uk`) is never allowed as a domain, and neither is a mail provider many people share. |
| RFC 8601 | Authentication-Results: the topmost one whose authserv-id is the owner's own server's (its IMAP host, or a host of the same registered domain) is the verdict, comments and folding allowed; others' are passed over. This relies on the server removing forged ones claiming its id (§ 5); a server that does not should not be used with domain entries. An account whose mail comes over Graph is vouched for by none. |
| RFC 7489 | DMARC: a domain on the list allows a message only when that verdict is `dmarc=pass` with `header.from` its From domain. |

## Not yet

- Microsoft 365 and Outlook.com: OAuth 2.0 sign-in (RFC 6749, 7636, 8252), Microsoft Graph,
  and XOAUTH2 for IMAP and SMTP.
- Tasks (VTODO).

## Deliberately not supported

- **POP3 (RFC 1939), for security reasons.** It downloads mail to the phone, usually removing
  it from the server, so a lost or stolen phone takes the only copy with it. Its sign-in
  sends the password itself (USER/PASS) or rests on APOP's broken MD5, and nothing on the server stays in
  step with what was read, moved or deleted. Outwright uses IMAP instead, which keeps the mail on
  the server. A server or a discovery answer that offers POP3 is not followed.
- **Other sign-in methods and servers that need no sign-in.** The password goes only inside
  TLS, so IMAP LOGIN, SMTP AUTH PLAIN or LOGIN and ManageSieve AUTHENTICATE PLAIN are all
  Outwright uses for a password; no other AUTHENTICATE mechanism, CRAM-MD5 or SCRAM, and no SMTP relay without AUTH. Certificates must be trusted by the
  iPhone.
- **IMAP4rev2-only servers (RFC 9051).** IMAP4rev1 is required.
- **DPoP (RFC 9449) with the owner's own servers.** Bearer tokens are what the own-server profile asks of a client (draft-ietf-mailmaint-oauth-public § 3.8), and a token goes only to the resources its server named, over TLS.
- **draft-ietf-mailmaint-pacc.** Servers are found by their SRV records and the usual names, and their OAuth by RFC 9728 or the OAUTHBEARER failure answer; no configuration document is read.
