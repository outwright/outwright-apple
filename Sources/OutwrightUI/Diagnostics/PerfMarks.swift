// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OSLog
import OutwrightClient

/// What a step of the perf sequence waits for to be on screen.
public enum PerfMark: String, Sendable, CaseIterable {
    case list, message, search, sheet, calendar, contacts
}

/// Marks, for the perf runs, when a screen's content is shown: a signpost `shown` (category
/// `perf`) with the mark as its message, which Instruments records beside the hangs and hitches.
/// Only a build that sets `OutwrightPerfMarks` YES marks anything (the e2e build and the Mac's perf
/// build); every other build does nothing.
@MainActor
final class PerfMarker {
    private let emit: ((PerfMark) -> Void)?
    /// The content each mark was last given, so a redraw of the same content marks nothing.
    private var last: [PerfMark: AnyHashable] = [:]

    init(settings: BuildSettings, emit: @escaping (PerfMark) -> Void) {
        self.emit = settings.value("OutwrightPerfMarks") == "YES" ? emit : nil
    }

    /// Whether this build marks anything.
    var isOn: Bool { emit != nil }

    /// Marks mark as shown with content, unless that content was the last it was shown with; content
    /// is worked out only in a build that marks.
    func shown(_ mark: PerfMark, content: @autoclosure () -> AnyHashable) {
        guard let emit else { return }
        let content = content()
        guard last[mark] != content else { return }
        last[mark] = content
        emit(mark)
    }
}

@MainActor
enum PerfMarks {
    private static let signposter = OSSignposter(subsystem: logSubsystem, category: "perf")
    /// The mark logged too, at notice so the system keeps it: a long recording drops its oldest
    /// signposts, the log does not (a perf run reads the marks from it).
    private static let logger = Logger(subsystem: logSubsystem, category: "perf")
    private static let marker: PerfMarker = {
        let marker = PerfMarker(settings: .main) { mark in
            signposter.emitEvent("shown", "\(mark.rawValue, privacy: .public)")
            logger.notice("shown \(mark.rawValue, privacy: .public)")
        }
        // Each touch or key marked too, from the first content on: a step runs from it.
        if marker.isOn {
            PerfInput.start {
                signposter.emitEvent("input")
                logger.notice("input")
            }
        }
        return marker
    }()

    /// Marks mark as shown with content (perf builds only).
    static func shown(_ mark: PerfMark, content: @autoclosure () -> AnyHashable) {
        marker.shown(mark, content: content())
    }
}
