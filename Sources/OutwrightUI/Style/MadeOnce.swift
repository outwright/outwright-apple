// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// A view's model, made the first time it is asked for and the same ever after: kept in the view's
/// `@State`, so a redraw, which makes the view again, makes no model (a model made as an argument
/// is made each time and thrown away, after joining the app's listeners).
@MainActor final class MadeOnce<Model: AnyObject> {
    private var made: Model?

    func callAsFunction(_ make: () -> Model) -> Model {
        if let made { return made }
        let model = make()
        made = model
        return model
    }
}
