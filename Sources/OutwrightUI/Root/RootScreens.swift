// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The models of the root view's screens, made once for the app. SwiftUI makes the root view again
/// each time the scene's content is evaluated, and a model made anew lists the mail and reads the
/// calendars at once: made in the view, every evaluation asked the engine again, and what those
/// answers changed set off the next evaluation.
@MainActor
final class RootScreens {
    let inbox: InboxModel
    let drawer: DrawerModel
    let calendar: CalendarModel
    let contacts: ContactsModel

    init(app: AppModel) {
        inbox = InboxModel(
            app: app, scope: app.scope, refresher: { await app.pullRefresh() }, pending: app.pendingMail)
        drawer = DrawerModel(app: app, selected: nil, pending: app.pendingMail)
        calendar = CalendarModel(app: app)
        contacts = ContactsModel(app: app)
    }
}

/// What each app model's root view made, kept as long as the model.
@MainActor private let madeScreens = NSMapTable<AppModel, AnyObject>.weakToStrongObjects()

extension AppModel {
    /// The root view's screens, made by `make` the first time and the same ones every time after.
    func screens<Screens: AnyObject>(_ make: () -> Screens) -> Screens {
        if let made = madeScreens.object(forKey: self) as? Screens { return made }
        let made = make()
        madeScreens.setObject(made, forKey: self)
        return made
    }
}
