// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Testing

extension Trait where Self == TimeLimitTrait {
    /// The backstop of a scenario: a test that is still running after two minutes fails, whatever
    /// it waits for. The one place a time limit is written (`.swiftlint-tests.yml` lets it through).
    public static var scenario: Self { .timeLimit(.minutes(2)) }
}
