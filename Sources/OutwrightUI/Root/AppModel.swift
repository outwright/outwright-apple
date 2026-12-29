// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import Observation
public import OutwrightClient
import OutwrightHandover

/// What the whole app shares: the engine, the tab, the mail scope, the drawer and compose.
@Observable @MainActor
public final class AppModel {
    /// The engine's protocol over the owner's own connection, which the screens moved onto the
    /// engine read and act through; a new one after the engine was gone (`engineToFront`).
    @ObservationIgnored public internal(set) var client: EngineClient
    public var helpTopic: String?  // the id the Mac's help window opens; cleared once shown
    /// The engine's lifecycle: its owner pipe, suspension and resumption.
    @ObservationIgnored let host: any EngineHosting
    /// The daemon this app starts on demand, where it is one (the Mac).
    public var daemon: DaemonLifecycle? { host as? DaemonLifecycle }
    /// Whether the engine answers: a screen shows `gone` as its error state, never a spinner.
    public internal(set) var engineStatus = EngineStatus.starting { didSet { engineStatusChanged() } }
    /// The calls waiting for the engine to answer (`engineThere`), by an id of their own.
    @ObservationIgnored var engineWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    /// The accounts as the engine has them, in the owner's order, those turned off here too: Settings'.
    public internal(set) var heldAccounts: [EngineAccount] = [] {
        didSet {
            let shown = heldAccounts.filter { !$0.off }
            if shown != engineAccounts { engineAccounts = shown }
        }
    }
    /// Those of `heldAccounts` that are on: every other screen's, kept as it changes.
    public internal(set) var engineAccounts: [EngineAccount] = [] { didSet { keepCalendarReads() } }
    /// The engine has answered which accounts there are at least once: none before is not taken for no account.
    public internal(set) var engineAccountsRead = false
    /// The accounts being removed, apart from `engineAccounts`: a removal cut off (the app
    /// suspended) that the engine finishes (`SettingsModel.finishRemovals`).
    public internal(set) var engineLeaving: [EngineLeavingAccount] = []
    /// Each account's settings as the engine last gave them (`accounts.get`), by its id.
    public internal(set) var accountDetails: [String: EngineAccountDetails] = [:]
    /// What Settings changes on the engine: accounts' settings, subscriptions, the default signature.
    public let settings = SettingsModel()
    /// Every account's folders as the engine has them, kept current by its broadcasts.
    public internal(set) var engineFolders: [MailFolder] = [] { didSet { specialHolders = nil } }
    /// Each account's folders that hold a special folder somewhere under them, worked out once
    /// from `engineFolders` and dropped whenever they change (`foldersHoldingSpecial(of:)`).
    @ObservationIgnored var specialHolders: [String: Set<String>]?
    /// The engine's folder changes waiting for the server and refused, kept current by `folders` broadcasts.
    public internal(set) var folderChanges = MailFolderChanges()
    /// Counts the engine's `calendar` broadcasts: what shows the calendar's events (the meeting card)
    /// reads them again when it moves.
    public internal(set) var calendarChanges = 0 { didSet { keepCalendarReads() } }
    /// Counts the engine's `blocked` broadcasts (and lost broadcasts): the list of blocked senders
    /// reads them again when it moves.
    public internal(set) var blockedSendersChanges = 0
    /// Counts the engine's starts and resumes: a screen reads again what it asked in vain.
    public internal(set) var engineAnswers = 0 { didSet { keepCalendarReads() } }
    /// What the calendar's screens read on, set only when it is another (`keepCalendarReads`).
    public internal(set) var calendarReads = CalendarReads(ready: false, answers: 0, accounts: [], changes: 0)
    /// Counts the engine's `contacts` broadcasts and the owner's own contact edits: the contact list
    /// and the person card read them again when it moves.
    public internal(set) var contactChanges = 0
    /// Counts each contact's changes by its engine id: its picture is read again when it moves.
    public internal(set) var contactStamps: [String: Int] = [:]
    /// The person cards that follow the contacts, mail and events they show, and the contact lists
    /// that follow the contacts.
    @ObservationIgnored var cardListeners: [UUID: CardListener] = [:]
    @ObservationIgnored var contactListeners: [UUID: AsyncStream<Void>.Continuation] = [:]
    /// The contacts' pictures read from the engine, by contact id (empty: none), until it changes.
    @ObservationIgnored var contactPhotos: [String: Data] = [:]
    /// The ids in `contactPhotos`, the one read longest ago first.
    @ObservationIgnored var contactPhotoOrder: [String] = []
    /// The phone's copy of the accounts' contacts, where this build can write the iPhone's
    /// Contacts; nil where it can't (the Save contacts to iPhone switch is not offered).
    @ObservationIgnored public var phoneExport: PhoneExport?
    /// The lists that follow the engine's mail and folder broadcasts.
    @ObservationIgnored var mailListeners: [WeakMailListener] = []
    /// In the background with the engine suspended: nothing is asked of it until the return.
    @ObservationIgnored var engineSuspended = false { didSet { keepCalendarReads() } }
    /// The engine answering now has been told the phone's zone, which it lays the events out in
    /// and keeps only while it runs: the calendar reads nothing before (#311).
    @ObservationIgnored var engineKnowsZone = false { didSet { keepCalendarReads() } }
    /// How often the engine was suspended, and whether a suspension cut `engineAnswered` short.
    @ObservationIgnored var engineSuspensions = 0
    /// How many engines that closed themselves were started again since the app was in the background.
    @ObservationIgnored var engineRestarts = 0
    /// The last suspension still held a file: work outliving its grace keeps a store connection
    /// until it ends, so the background task is kept for it.
    @ObservationIgnored public internal(set) var engineHeldFiles = false
    @ObservationIgnored var engineStartCutShort = false
    @ObservationIgnored var metered = MeteredWord()
    /// Reads the engine's broadcasts while its connection lasts.
    @ObservationIgnored var engineWatch: Task<Void, Never>?
    /// The reads of the folders and accounts under way, and what broadcasts told meanwhile.
    @ObservationIgnored var reloads = EngineReloads()
    /// The last move or delete, waiting out its undo window.
    public let pendingMail: PendingMail
    /// The accounts whose sync has ended at least once since the engine started; see `isFirstSync`.
    public internal(set) var syncedOnce: Set<String> = []
    /// The engine's work per account now (its activity broadcast); an account not in it is at rest.
    public internal(set) var engineActivity: [String: AccountActivity] = [:] {
        didSet { engineActivityChanged() }
    }
    /// The engine's work, every account's, summed up for the status line; nil at rest.
    public var workSummary: WorkSummary? { WorkSummary(engineActivity.values) }
    /// The status line, shown while the engine works.
    let workStatus = WorkStatus()
    public var selectedTab: Tab = .mail { didSet { if selectedTab != oldValue { usage.tabChanged() } } }
    /// The window's sections in the order the tabs show them, mail first: the same on every platform.
    public var sections: [Tab] { [.mail, .calendar, .contacts] }
    /// Usage statistics and What's new.
    public let usage = UsageModel()
    public var scope: MailScope = .allAccounts
    public var isDrawerOpen = false
    /// Counts the avatar's showing or hiding the iPad's sidebar (`toggleSidebar`), and the folders chosen.
    public internal(set) var sidebarToggles = 0
    public internal(set) var foldersChosen = 0
    public var composeRequest: ComposeRequest?
    /// The messages being written in windows of their own (the Mac), in the order they opened.
    public internal(set) var composeWindows: [ComposeRequest] = []
    /// The messages open in windows of their own (the Mac), in the order they opened.
    public internal(set) var messageWindows: [MessageRequest] = []
    /// The rows of the main window's mail list, in order (the Mac), read on a key press: a message's
    /// own window goes through them with Next and Previous Message. Nil with no list.
    @ObservationIgnored public internal(set) var mailListed: (@MainActor () -> [String])?
    /// Search (⌘F) asked for from a window without a search field (a message's own): the main
    /// window comes to the front and takes it, also when it opens for it.
    public internal(set) var searchWaits = false
    /// The windows handed out to open (`windowsToOpen`).
    @ObservationIgnored var openedWindows: Set<UUID> = []
    /// A compose sheet went away without ✕ or send and its draft could not be kept: a banner over
    /// the mail says so until the owner taps it away. Not a sheet or an alert, so it never contends
    /// with what opens next.
    public var draftNotKept: ComposeError?
    /// A compose sheet was left while its message was being sent, and the send failed: the message
    /// was kept in Drafts, and a banner over the mail says so until the owner taps it away.
    public var messageNotSent = false
    /// The last Sync or pull the owner started failed: a banner over the mail says so until one
    /// works or the owner taps it away.
    public var refreshFailed = false
    /// A message just sent, while the toast says it is being sent. A refusal shows as the account's
    /// attention (`SyncProblem.notSent`, leading to Drafts), from this sync or any later one.
    public internal(set) var sending: SendingMail?
    /// Waits out a held send's hold; a test gives its own, which it ends by hand.
    @ObservationIgnored var sendHoldWait: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// The person card to show: from the Contacts tab, or a sender or address in a message.
    public var personToShow: PersonRequest?
    /// Something to open once the sheet in front of it has gone (a second sheet can't be presented
    /// during a dismissal); the sheet's `onDismiss` calls `openPending()`.
    public var pendingCompose: ComposeRequest?
    /// The messages open in compose: a trip to the background keeps each before the suspension.
    @ObservationIgnored var openCompose: [WeakCompose] = []
    public var pendingPerson: PersonRequest?
    /// The event whose details to show: from the calendar, or a tapped reminder.
    public var eventToShow: EventRequest?
    /// An event waiting for the sheet in front of it to close.
    public var pendingEvent: EventRequest?
    /// Asks the open screen-level sheets to close (each one counts), so a tapped reminder's event can show.
    public internal(set) var localSheetCloses = 0
    @ObservationIgnored var openLocalSheets: Set<UUID> = []
    /// The local sheets that stand in the drawer, which go when it does.
    @ObservationIgnored var drawerLocalSheets: Set<UUID> = []
    /// Counts midnights and time-zone changes, which the calendar lays its days out again for.
    public internal(set) var clockChanges = 0
    /// The app's clock, which the calendar reads now and today from (a test may move it).
    @ObservationIgnored public var now: () -> Date = Date.init
    /// The last count of the app icon's number (`showBadge`), which the next one waits for.
    @ObservationIgnored var badgeWatch: Task<Void, Never>?
    /// The badge is shown (`showBadge` was called), counting only Focused mail or not.
    @ObservationIgnored var badgeShown = false
    @ObservationIgnored var badgeFocusedOnly = true
    /// A count of the badge waits for the one before it.
    @ObservationIgnored var badgeWaiting = false
    /// Sets the app icon's number.
    @ObservationIgnored public var setBadge: @Sendable (Int) async -> Void = { await AppModel.setBadgeCount($0) }
    /// Whether the engine takes this app for the owner (`Handshake.owner`), which it says when not.
    public internal(set) var engineTakesAppForOwner = true
    /// The daemon's confirms the Mac app answers (`OwnerConfirms`); none on the phone.
    @ObservationIgnored public var ownerConfirms: OwnerConfirms?
    /// Posts new-mail notices (the app gives iOS's notification centre); none by default.
    @ObservationIgnored public var postNotices: @Sendable ([PlannedNotice]) async -> Void = { _ in }
    /// The last claim of new mail (`announceNewMail`), which the next one waits for.
    @ObservationIgnored var noticeWatch: Task<Void, Never>?
    /// A claim of new mail waits for the one before it.
    @ObservationIgnored var noticeWaiting = false
    /// The view the Calendar tab opens in when a launch argument chooses one; otherwise the calendar
    /// opens in the view last chosen (`SettingsKeys.calendarMode`).
    @ObservationIgnored public var initialCalendarMode: CalendarMode?
    /// The contact editor to show; what a card sheet asked for, to open once it has gone (`afterCard`).
    var contactEditor: ContactEditorRequest?
    @ObservationIgnored var afterCardClosed: (() -> Void)?
    /// The event editor to show, and the one waiting for the event's details to close.
    var eventEditor: EventEditorRequest?
    var pendingEventEditor: EventEditorRequest?
    /// The Mac's quick event, open beside the slot clicked.
    var quickEvent: QuickEventRequest?
    /// Add account is open (Settings pushes its own page instead).
    public var isAddingAccount = false {
        didSet {
            guard isAddingAccount, !oldValue else { return }
            addingFirstAccount = heldAccounts.isEmpty
            usage.setupBegan()
        }
    }
    /// Add account opened with no account yet: a screen that cannot be left until one is added.
    public private(set) var addingFirstAccount = false
    public var isShowingSettings = false
    /// Counts the asks for the Mac's Settings window, which stands in for the Settings sheet there.
    public internal(set) var settingsWindowRequests = 0
    /// Counts the asks for the phone's Settings sheet: one already open goes where it is asked to.
    public internal(set) var settingsSheetRequests = 0
    /// Counts the asks for the Mac's main window to open or come to the front, for a sheet on it.
    public internal(set) var mainWindowRequests = 0
    /// Where settings opens over the list when settings opens; nil opens the list.
    public internal(set) var settingsPlace: SettingsPlace?
    public var isShowingHelp = false
    /// The modules' restore at the first run (`Modules.firstRunRestore`): under way, or done and
    /// shown until the owner closes it; nil otherwise.
    public var firstRunRestore: FirstRunRestorePhase?
    /// Its screen is up: the restore has taken longer than a moment (one with nothing to bring ends
    /// before it shows), or it is done.
    public internal(set) var firstRunRestoreShown = false
    /// That restore, tried once per launch.
    @ObservationIgnored var firstRunRestoreTask: Task<Void, Never>?
    /// Setting accounts up: the setup file, the direct move, signing in with a provider.
    public let setup = AccountSetupModel()
    /// App lock on the phone and tablet: one for the app, shared by every window.
    public let lock = AppLock()
    /// The search button in the header opens search.
    public var isSearching = false { didSet { searchChanged() } }
    /// The open search, kept while the window moves it between the cover and the columns.
    public internal(set) var search: SearchModel?
    /// What search starts with when it opens (a launch argument, the query before a resize), else empty.
    public var searchText = ""
    /// Search stands in the list column, results beside it (an iPad), instead of covering the screen.
    public var searchInColumns = false {
        didSet { searchColumnsChanged(from: oldValue) }
    }
    /// The search result open in the reading pane beside search in the columns.
    public var searchSelection: String?
    /// Accounts whose last synchronisation failed, and why.
    public internal(set) var syncProblems: [AccountProblem] = []
    /// What the last look found wrong with the accounts (sync problems, then the modules' items);
    /// `attention` adds what the accounts themselves say.
    var reportedAttention: [AttentionItem] = []
    /// A sign-in started over a root (from a banner, or a switch to the server's sign-in) failed:
    /// what to tell the owner.
    public var signInFailure: SignInFailure?
    /// The accounts whose sign-in a banner started and that is still under way.
    var signingIn: Set<String> = []
    /// The look for attention under way, and whether another is wanted after it.
    @ObservationIgnored var attentionLooks = AttentionLooks()
    /// A message to show on top of the list (from outside the list, such as a launch argument).
    public var messageToOpen: String? { didSet { if messageToOpen != nil { messageOpening() } } }
    /// What the platform has; the phone's unless the shell sets another (the Mac's, after init).
    public var capabilities: PlatformCapabilities = .phone
    /// What this build is made of beyond the open core (its composition).
    @ObservationIgnored public var modules = Modules()
    /// Push and notifications: push itself, asking to notify, the Notifications switches, Do Not Disturb.
    public let push = NotificationsModel()
    /// The handover from the Swift engine on a phone upgraded from it.
    public let handover = HandoverModel()
    /// The app came to the front at least once, so an engine that answers no accounts shows Add account.
    @ObservationIgnored var hasAppeared = false
    /// The last change of scene phase, which the next one waits for.
    @ObservationIgnored var phaseChange: Task<Void, Never>?
    /// The last return to the front: a return waits for no trip to the background, only for this.
    @ObservationIgnored var frontChange: Task<Void, Never>?
    /// Counts the returns to the front: a trip to the background queued before one is dropped.
    @ObservationIgnored var phaseGeneration = 0
    /// What a launch in the background leaves for the next return to the front (the badge, push's work).
    @ObservationIgnored var launchFollowUps: (@MainActor () async -> Void)?
    /// The time a trip to the background's grace is counted in (a test gives a clock it moves).
    @ObservationIgnored var graceClock: () -> ContinuousClock.Instant = { ContinuousClock.now }
    /// Reaching a daemon that went again, and what Quit asks about and waits for (`MacWork`).
    @ObservationIgnored var macWork = MacWork()
    /// What the last return to the front does once the watching has started: the look at what
    /// needs attention.
    @ObservationIgnored var frontFollowUps: Task<Void, Never>?
    /// Where Drafts was opened from with the Drafts button, to go back to when it is closed.
    @ObservationIgnored var scopeBeforeDrafts: MailScope?
    /// The engine's folder refusal each account's banner shows, so dismissing it clears that one only.
    @ObservationIgnored var shownFolderRefusals: [String: String] = [:]

    /// `pendingMail` holds staged changes through their undo window (a test gives one whose window
    /// ends when the test says).
    public init(client: EngineClient, host: any EngineHosting, pendingMail: PendingMail = PendingMail()) {
        self.client = client
        self.host = host
        self.pendingMail = pendingMail
        pendingMail.commitChanges = { [weak self] changes in await self?.commitMail(changes) }
        setup.app = self
        handover.app = self
        push.app = self
        usage.app = self
        settings.app = self
        push.reloadDoNotDisturb()
    }

    /// The app is on screen: with no account yet, adding one is the first thing it shows (#58).
    /// Accounts the engine has not answered yet are not taken for none: Add account shows once it
    /// answers none. A setup file opened at launch goes first.
    public func appeared() {
        hasAppeared = true
        showFirstRunIfNoAccount()
    }

    /// With the app on screen and the engine's answer of no account, Add account opens, unless a
    /// setup file is to open.
    func showFirstRunIfNoAccount() {
        guard hasAppeared, engineAccountsRead, heldAccounts.isEmpty, !handover.pending, !handover.outstanding,
            handover.screen == nil
        else {
            return
        }
        guard setup.setupFileToOpen == nil, setup.pendingSetupFile == nil, firstRunRestore == nil else { return }
        // The modules bring the setup back first when they can; Add account opens only when they don't.
        if let restore = modules.firstRunRestore, firstRunRestoreTask == nil {
            firstRunRestore = .restoring
            firstRunRestoreTask = Task { await restoreAtFirstRun(restore) }
            Task {
                try? await Task.sleep(for: Self.firstRunRestoreShows)
                if firstRunRestore == .restoring { firstRunRestoreShown = true }
            }
            return
        }
        isAddingAccount = true
    }

    /// The engine has said there is no account that is on (not merely not answered yet).
    public var hasNoAccount: Bool {
        engineAccountsRead && engineAccounts.isEmpty
    }

    public var title: String {
        guard let folder = folderInView else { return L10n.string("Inbox") }
        return FolderNames.name(folder)
    }

    /// Opens what waited for a sheet to close.
    public func openPending() {
        if let request = pendingCompose {
            pendingCompose = nil
            composeRequest = request
        }
        if let request = pendingPerson {
            pendingPerson = nil
            personToShow = request
        }
        if let open = afterCardClosed {
            afterCardClosed = nil
            open()
        }
        if let request = pendingEventEditor, quickEvent == nil {
            pendingEventEditor = nil
            eventEditor = request
        }
        if let request = pendingEvent, !isPresenting {
            pendingEvent = nil
            eventToShow = request
        }
        if let request = setup.pendingSetupFile, !isPresenting, eventToShow == nil {
            setup.pendingSetupFile = nil
            setup.setupFileToOpen = request
        }
    }

    /// The compose sheet went without ✕ or send, so it can't ask: its draft is kept, or the inbox's
    /// banner says it could not be.
    @discardableResult
    func composeGone(_ model: ComposeModel) -> Task<Void, Never> {
        let wasSending = model.isSending
        return Task {
            do throws(ComposeError) {
                try await model.close()
                if wasSending, !model.isSent { messageNotSent = true }
            } catch {
                // A send or a new draft not confirmed is neither called not sent nor kept again.
                // #240 text: not confirmed
                draftNotKept = error
            }
        }
    }
}
