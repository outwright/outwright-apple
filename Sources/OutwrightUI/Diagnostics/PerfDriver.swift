// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OSLog
import OutwrightClient

/// Drives the perf sequence from inside the app, for the perf runs: each step names itself in the
/// log (`step <name>`), marks its input as a touch does (`input`), then does what the step's tap
/// does, through the same call, and waits as the sequence does between steps. A UI test drives the
/// app through its accessibility, which runs on the main thread and holds the app back by as much
/// as it measures; driven from inside, what is timed, from the input to the content mark
/// (`PerfMarks`), is the app's own. Only a build that marks (`OutwrightPerfMarks`) launched with
/// `--perf-drive` runs it.
@MainActor
enum PerfDriver {
    private static let logger = Logger(subsystem: logSubsystem, category: "perf")

    /// Whether this launch is driven.
    static var isRequested: Bool {
        BuildSettings.main.value("OutwrightPerfMarks") == "YES"
            && ProcessInfo.processInfo.arguments.contains("--perf-drive")
    }

    /// Runs the sequence once the Inbox shows its mail; `step end` when it is done.
    static func run(app: AppModel, inbox: InboxModel) async {
        guard isRequested else { return }
        while inbox.sections.isEmpty {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
        // Past the catch-up sync the perf runs wait out (30 s) and the window put in place, so the
        // steps measure the app, not the sync.
        try? await Task.sleep(for: .seconds(40))
        let folders = app.engineFolders
        let account = folders.first { $0.kind == .inbox }?.account
        let inAccount = { (kind: MailFolderKind) in folders.first { $0.account == account && $0.kind == kind } }

        await step("switch Other") { inbox.inboxClass = .other }
        await step("switch Focused") { inbox.inboxClass = .focused }
        if let archive = inAccount(.archive) {
            await step("folder Archive") { app.open(archive.id) }
        }
        if let sent = inAccount(.sent) {
            await step("folder Sent") { app.open(sent.id) }
        }
        if let home = inAccount(.inbox) {
            await step("back to the Inbox") { app.open(home.id) }
        }
        for (name, filter) in [("Unread", MailListFilter.unread), ("Flagged", .flagged),
                               ("Has attachments", .attachments), ("All", .all)] {
            await step("filter \(name)") { inbox.filter = filter }
        }
        for again in ["", " again"] {
            await step("compose\(again)") { app.compose(.new) }
            // Closed again unwritten: the sheet, or on the Mac its window (closed once its request
            // is gone), so no compose stays open under the steps after it.
            app.composeRequest = nil
            app.composeWindows.removeAll()
            try? await Task.sleep(for: .seconds(1))
        }
        for again in ["", " again"] {
            await step("calendar\(again)") { app.selectedTab = .calendar }
            await step("contacts\(again)") { app.selectedTab = .contacts }
            await step("mail\(again)") { app.selectedTab = .mail }
        }
        // Last, mark all read on the whole Inbox: the engine marks the rest of it in the background
        // while the steps after it run, and the steps before it measure the app alone.
        await step("mark all read") { inbox.markAllRead() }
        await step("filter Unread after") { inbox.filter = .unread }
        await step("filter All after") { inbox.filter = .all }
        logger.notice("step end")
    }

    /// One step: its name, its input, its action, then the pause before the next.
    private static func step(_ name: String, _ act: () -> Void) async {
        logger.notice("step \(name, privacy: .public)")
        logger.notice("input")
        act()
        try? await Task.sleep(for: .seconds(1.5))
    }
}
