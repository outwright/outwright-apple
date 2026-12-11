// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// What the model keeps for a daemon it reaches and for the Mac's Quit: the attempts to reach a daemon
/// that went (`reachDaemonAgain`), the editors open (`UnsavedWork`) and the saves closing screens made.
struct MacWork {
    /// The waits before each attempt to reach a daemon that went, and so how many attempts there are.
    var reconnectDelays: [Duration] = [
        .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(30), .seconds(30), .seconds(30)
    ]
    /// The attempts made to reach the daemon again since it went.
    var reconnects = 0
    /// The attempts in progress, which Quit ends.
    var reconnect: Task<Void, Never>?
    /// The editors open now, which the Mac's Quit asks about while they hold changes.
    var openEditors: [OpenEditor] = []
    /// The saves screens made as they closed (the settings'), which Quit waits for.
    var closingSaves: [Task<Void, Never>] = []
}

extension AppModel {
    /// The waits before each attempt to reach a daemon that went while the app runs (the Mac).
    public var reconnectDelays: [Duration] {
        get { macWork.reconnectDelays }
        set { macWork.reconnectDelays = newValue }
    }

    var engineReconnects: Int {
        get { macWork.reconnects }
        set { macWork.reconnects = newValue }
    }

    var engineReconnect: Task<Void, Never>? {
        get { macWork.reconnect }
        set { macWork.reconnect = newValue }
    }

    var openEditors: [OpenEditor] {
        get { macWork.openEditors }
        set { macWork.openEditors = newValue }
    }

    var closingSaves: [Task<Void, Never>] {
        get { macWork.closingSaves }
        set { macWork.closingSaves = newValue }
    }
}
