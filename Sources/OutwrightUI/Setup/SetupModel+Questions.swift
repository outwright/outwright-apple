// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// Before a restore: a switch per account, and after the button each difference the engine asks,
/// in turn. The same for a file and for a setup straight from another device.
extension SetupModel {
    /// Whether the account (by address) is brought here.
    public func isIncluded(_ address: String) -> Bool { !leavingOff.contains(address.lowercased()) }

    /// Whether the account (by address) must come: the kept setup is read on it.
    public func isFixed(_ address: String) -> Bool { fixedAccounts.contains(address.lowercased()) }

    /// Brings the account (by address) here, or leaves it off this device; only while the list waits
    /// for the button.
    public func setIncluded(_ address: String, _ included: Bool) {
        guard answeringList != nil, !isAdding, question == nil, !isFixed(address) else { return }
        if included {
            leavingOff.remove(address.lowercased())
        } else {
            leavingOff.insert(address.lowercased())
        }
    }

    /// The owner's answer to `question`: take the other side's, or keep this device's.
    public func answer(useOther: Bool) {
        guard question != nil, let answering else { return }
        self.answering = nil
        question = nil
        answering.resume(returning: useOther ? .use : .keep)
    }

    /// Waits for the owner's answer to one of the engine's questions: the list until the button
    /// (`bringHere`), a difference as `question`. Another while one waits is stopped.
    func choose(_ asked: SetupQuestion) async -> SetupAnswer {
        switch asked.kind {
        case .list:
            guard answeringList == nil else { return .cancel }
            isAdding = false
            fixedAccounts = Set(asked.fixed)
            leavingOff = Set(asked.leftOff.map { $0.lowercased() }).subtracting(fixedAccounts)
            return await withCheckedContinuation { answeringList = $0 }
        case .send, .code:
            return .cancel
        default:
            guard answering == nil else { return .cancel }
            question = asked
            return await withCheckedContinuation { answering = $0 }
        }
    }

    /// The button: the list is answered with the accounts left off. False when no list waits.
    func bringHere() -> Bool {
        guard let list = answeringList, question == nil else { return false }
        answeringList = nil
        isAdding = true
        list.resume(returning: .use(leavingOff: leavingOff.sorted()))
        return true
    }

    /// Ends every question unanswered: the engine is told to stop, and adds nothing.
    func endQuestions() {
        question = nil
        isAdding = false
        let waiting = answering
        answering = nil
        waiting?.resume(returning: .cancel)
        let list = answeringList
        answeringList = nil
        list?.resume(returning: .cancel)
    }
}
