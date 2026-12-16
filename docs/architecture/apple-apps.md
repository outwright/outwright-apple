# Outwright: the Apple apps

**Status:** the architecture of the iPhone, iPad and Mac apps, a living contract under the [overall architecture](../architecture.md). They are built from two Swift packages, the open one (`Package.swift`) and the full build's closed one, which depends on the open one and never the reverse. The apps differ in how they reach the engine: the iPhone and iPad app links it, the Mac app is a client of the daemon. Both are clients like any other and speak only the [protocol](protocol.md).

## The modules

The package's target graph is the layering: a module imports only what its target lists.

| Module | Job | Imports |
|---|---|---|
| `OutwrightClient` | the protocol over a byte stream; the build's values from Info.plist; the engine's host in an app's process (the bound engine behind protocols `App/` implements) and the services iOS gives it; the extension's push handling | nothing of ours |
| `OutwrightUI` | the screens, in SwiftUI; reads and acts through `OutwrightClient`, never speaks a mail protocol | client, handover |
| `OutwrightPhone` | what the phone app does around the engine and the screens: a tapped notification, push and the relay's wake, background refresh, the engine's lifecycle; iOS's own APIs behind protocols `App/` implements | client, UI |
| `OutwrightMacShell` | what the Mac app does: the daemon found and launched, the command line on the PATH and in Claude Desktop, Quit, Check for Updates (asking the address the build names in `OutwrightUpdateEndpoint` with the app's version, the system's, the processor and the install's random id, else GitHub's latest release with nothing reported; automatic unless the owner turns it off) and Uninstall Outwright (each the way the app was installed: Homebrew, the release's installer or a build of one's own), the menus and windows | client, UI |
| `OutwrightGmail` | what Add account shows for Gmail | UI |
| `OutwrightHandover` | reads once what an earlier version of the app kept on an upgraded phone and hands it to the engine as a setup file; frozen | nothing of ours |
| `OutwrightClientFakes` | an engine answering from a script, and a fake HTTP server on loopback; test support, never a dependency of a product module | client |
| `OutwrightHandoverFakes` | a keychain in memory for the handover's tests; test support, never a dependency of a product module | handover |

The full build adds the closed package's modules, each on the open ones and none on another feature's: Microsoft's sign-in and what Add account shows for it, the OpenPGP and S/MIME screens (over a shared part for protecting a message being written), Plus, the setup of the owner's own push worker, the optional usage statistics and their consent, the closed parts of the handover, and support (the form and the diagnostics report), which the build adds to Help as items of its own (`Modules.helpItems`): the open build has no support.

`App/` is what no test on the Mac can reach: the entry points of the apps and the notification extension, their plists, entitlements and assets, the compositions, and the thin glue to UIKit, BackgroundTasks, AuthenticationServices and the bound engine (`App/Shared/Engine`).

## How each app reaches the engine

- **The iPhone and iPad app** links the engine (`Engine.xcframework`) and hosts it in its own process. It talks to it over the owner's pipe, gives it iOS's services through the platform interfaces (the keychain, notifications, the sign-in sheet, Bonjour, App Attest), and drives its states as iOS suspends and wakes the app ([the engine](engine.md), Suspension).
- **The notification extension** and the app's background work open the one-shot engine for the account they are for, read what they need, and close it. The extension shows new mail from what the engine fetched, never from what the push carried. The app's background work (a refresh, the relay's wake) runs under a background task of its own and to one deadline from its start: at the deadline, or when iOS ends the task, the engine is interrupted and closed, and the task ends only after the close, so iOS never suspends the app holding the engine's files. When the app comes to the front it takes the home back: it interrupts and closes its own background work's engine, and asks the extension for the home with a Darwin notification under the app group, at which the extension closes its engine and hands over the push as it came.
- **The Mac app** carries the daemon and the `outwright` command inside it (`Contents/Helpers`), starts the daemon when none runs, and talks to it over its socket as an app the system verifies, so its connection is the owner's.

The screens are the same code on every one of them; what differs is the shell (`OutwrightPhone`, `OutwrightMacShell`) and the composition.

The screens' shared state is `AppModel` (`OutwrightUI`): it keeps the engine's connection, the accounts and folders, and owns one model per domain, each with its own state: setting accounts up (`app.setup`), the handover (`app.handover`), push and notifications (`app.push`), usage and What's new (`app.usage`) and settings (`app.settings`). A domain model holds `AppModel` weakly and reaches the engine and the other domains only through it.

## The compose editor

The owner's part of a message is written as HTML in a locked, editable web view (`Sources/OutwrightUI/Compose/Editor/`): `WebEditor` and its `EditorController` load a page of our own around the HTML `mail.compose` answers, and our editing script, in its own content world, applies the formatting bar, inserts pictures by `cid:`, swaps the signature in the first `div#Signature` outside a quote (adding it at the end when the message started without one), and takes every paste and drop itself: HTML cleaned (no ids, and none of the neutral colours, black, white and greys, that are the source app's light or dark appearance, so the text follows the reader's background), text as text, pictures to the app as bytes, other dropped files attached, and, where pictures from the web are allowed, a pasted web picture fetched by the app (`PictureFetcher`) to go in as the message's own, as a message embeds its pictures (where they are not, it is never fetched and is left out); a `blob:` picture that got in anyway is made a `cid:` one before the body is read. It tells `ComposeModel` through `ComposeEditorEvents` that the body was edited at the first keystroke, and reports the body once the owner pauses for 300 ms (at most every 2 s while they type on). The model keeps the last HTML reported unobserved (the screen redraws only for what a report changes), reads the page once more before it keeps or sends (and as the editor goes, so a window closed right after typing keeps it), and on iOS a finger coming down on the editor lets go of the fields' SwiftUI focus first (`TouchNotice`, `ComposeText`), which would otherwise take the keyboard back from the web view, and the text takes the keyboard once the field has gone, and writes `html` through `mail.write`; a body never edited goes as it started. The engine still cleans the HTML, makes the text part and adds the quote. Pictures the owner adds are files with a content id of their own, served to the page from memory; one the text named and no longer does is not sent, a file whose content id it never named goes, and only files the text doesn't show are chips. What a paste, drop or fetch could not add is said in the toolbar's attach alert.

## Compositions and builds

- **A composition** is the one file per app and extension that registers its providers and features: `App/Compositions/` for the open build, the closed package's own for the full build. Shared code asks the registries and never names a feature.
- **A build is its spec:** the open build (`App/open.yml`) and the full build both include `App/app.yml` and each adds its composition, its engine and its values. What a build needs (a relay, an app group, a registration) is read from Info.plist at launch (`BuildSettings`) and passed to the engine at its start, never `#if`.
- **The e2e builds** add the test hooks and the sample mode, which are in no other build.

## The apps' side of the rules

- **Never crash:** no traps in product code; errors are typed and thrown.
- **No web view** outside `Sources/OutwrightUI/Reading/`, where a message's HTML is shown sandboxed, and the compose editor's `Sources/OutwrightUI/Compose/Editor/`, where the owner's part is written in a page locked the same way (`EditorConfiguration`: the page's JavaScript off, our editing script in a content world of its own, Reading's rule list and store): in both, nothing in the HTML runs, and nothing is fetched unless the owner asks for its pictures.
- **Secrets are the engine's:** the app's code touches the keychain only as the secret store the engine calls through its platform interface (and the handover, reading once what an earlier version kept, under the keychain services the build names: none in the open build). The screens never see a secret, only whether one is set.

## Testing

The modules are tested on the Mac without a simulator: the screens' models against `OutwrightClientFakes`, the shells against fakes of the iOS APIs they sit behind. End-to-end tests run the built e2e app on a simulator against test servers.
