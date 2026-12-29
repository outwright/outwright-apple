// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI

/// What app lock shows in place of the app: its background and a lock, never mail. After a cancelled
/// or failed ask it offers Unlock, which asks again.
public struct LockCoverView: View {
    let lock: AppLock

    public init(lock: AppLock) {
        self.lock = lock
    }

    public var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 24) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                if lock.lastAttemptFailed {
                    Button {
                        Task { await lock.unlock() }
                    } label: {
                        Text(ui: "Unlock")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .accessibilityIdentifier("appLock.unlock")
                }
            }
        }
    }
}
