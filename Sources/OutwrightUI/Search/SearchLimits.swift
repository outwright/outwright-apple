// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// The sizes a search is held to; a test sets them small, so a few results cross every one.
struct SearchLimits: Sendable {
    /// Most mail one search keeps.
    var local = SearchModel.localLimit
    /// Most people, events and suggestions under All.
    var all = SearchModel.allLimit
    /// Most people under People.
    var people = SearchModel.peopleLimit
    /// The most pages one search of a person's mail is read for.
    var pages = SearchModel.maxPages
}
