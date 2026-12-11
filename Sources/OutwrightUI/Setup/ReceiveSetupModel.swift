// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import Observation
public import OutwrightClient

/// Receiving the setup straight from another device, through the engine (`setup.pair`): show the
/// code it makes, wait for the device that scans it, bring here what it sends.
@MainActor @Observable
public final class ReceiveSetupModel {
    /// Why receiving ended.
    public enum Failure: Error, Sendable, Equatable {
        /// No device connected while the code was valid.
        case expired
        /// The device that connected does not hold the code (or the link was tampered with): the code is spent.
        case handshake
        /// The other device cancelled.
        case stopped
        /// The connection dropped, or the other device stopped answering.
        case lost
        /// This device could not listen on the local network.
        case cannotListen
        /// A device connected and did not finish connecting in time: the code is spent, but no stranger is blamed.
        case spent
        /// The setup came from a newer version of the app, which this one cannot read.
        case newerVersion
        /// A scanned code is not a pairing code.
        case notACode
        /// A scanned code is of a device that receives too: it shows the code to receive with, not to send from.
        case receivesToo
        /// A scanned code is of a newer version of the app.
        case newerCode
        /// The device of a scanned code was not found: it is not nearby, or one of the two is not allowed on
        /// the local network.
        case notFound
    }

    public enum State: Sendable, Equatable {
        case starting
        /// Connecting to the device that shows the code scanned here (`scan`); possibly "".
        case connecting(device: String)
        /// The owner is scanning the code a sending device shows (`beginScanning`); no code of this device
        /// shows meanwhile.
        case scanningCode
        /// The code to scan, valid until `expires`.
        case showing(String, expires: Date)
        /// Connected; the owner confirms on the other device.
        case waiting
        /// The setup came: the owner sees what comes, switches accounts off, taps the button and answers what
        /// differs before anything is restored, while the other device waits.
        case choosing(SetupPreview)
        case restoring
        case report(SetupReport)
        case failed(Failure)
    }

    public private(set) var state: State = .starting
    /// Where the setup came from, once it came.
    public private(set) var origin: SetupOrigin?

    /// Holds the owner's choices while they are asked, and asks for Contacts and notifications after.
    @ObservationIgnored let setup: SetupModel
    @ObservationIgnored private let restored: @MainActor () async -> Void
    @ObservationIgnored private let codeLife: Duration
    @ObservationIgnored private let now: @Sendable () -> Date
    /// The move running in the engine; cancelled, the engine ends it and tells the other device.
    @ObservationIgnored private var move: Task<Void, Never>?
    /// The move `stop` last ended: once it has run out, nothing it could still tell has reached this
    /// screen, the settle point a test waits on.
    @ObservationIgnored private(set) var stoppedMove: Task<Void, Never>?
    /// Each move's number: what an earlier one tells or ends with changes nothing.
    @ObservationIgnored private var run = 0
    /// Whether the other device connected in this move.
    @ObservationIgnored private var connected = false
    /// Whether the failure shown came while listening, before any device connected: the code was never used.
    @ObservationIgnored private var failedListening = false
    /// Whether this move follows a scanned code (`scan`) rather than showing one.
    @ObservationIgnored private var scanning = false
    /// Resumed once the code shows or the move ended, for `start` to return.
    @ObservationIgnored private var shown: CheckedContinuation<Void, Never>?

    /// `restored` is called after a restore that changed anything (the app reads its new accounts).
    /// `codeLife` is how long the engine keeps a code it showed (protocol.md: five minutes), counted
    /// from `now`.
    public init(
        setup: SetupModel, restored: @escaping @MainActor () async -> Void = {}, codeLife: Duration = .seconds(300),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.setup = setup
        self.restored = restored
        self.codeLife = codeLife
        self.now = now
    }

    /// A model that goes mid-move ends it, and the engine tells the other device.
    deinit {
        move?.cancel()
    }

    /// Has the engine make a new code and wait for the device that scans it; returns once the code
    /// shows (or the move failed). The rest goes on until the report or a failure. Ignored while a
    /// restore is under way.
    public func start() async {
        guard state != .restoring else { return }
        stop()
        state = .starting
        origin = nil
        connected = false
        scanning = false
        let run = run
        let client = setup.client
        let (steps, telling) = AsyncStream<SetupStep>.makeStream()
        // Every step told is taken before the end is: the end reads what the steps set.
        let consumer = Task { [weak self] in
            for await step in steps { self?.stepped(step, run: run) }
        }
        move = Task { [weak self] in
            let outcome: Result<SetupPairing, ClientError>
            do throws(ClientError) {
                outcome = .success(
                    try await client.pairSetup(
                        step: { telling.yield($0) },
                        ask: { [weak self] question in await self?.asked(question, run: run) ?? .cancel }))
            } catch {
                outcome = .failure(error)
            }
            telling.finish()
            await consumer.value
            await self?.ended(outcome, run: run)
        }
        await withCheckedContinuation { shown = $0 }
    }

    private func settled() {
        let waiting = shown
        shown = nil
        waiting?.resume()
    }

    /// The owner chose to scan the code a sending device shows instead of showing one.
    /// This device's own code is ended meanwhile (the engine stops listening for it), so that its running out
    /// cannot replace the scanner. Only from a code that shows.
    public func beginScanning() {
        guard case .showing = state else { return }
        stop()
        state = .scanningCode
    }

    /// Scans the code a sending device shows (a Mac's, whose code says it sends) and has the engine
    /// connect to it; returns once the other device is found and sends its list (or the move failed).
    /// Ignored while a restore is under way.
    public func scan(_ text: String) async {
        guard state != .restoring else { return }
        stop()
        state = .connecting(device: "")
        origin = nil
        connected = false
        scanning = true
        let run = run
        let client = setup.client
        let (steps, telling) = AsyncStream<SetupStep>.makeStream()
        let consumer = Task { [weak self] in
            for await step in steps { self?.stepped(step, run: run) }
        }
        move = Task { [weak self] in
            let outcome: Result<SetupPairing, ClientError>
            do throws(ClientError) {
                outcome = .success(
                    try await client.pairSetup(
                        code: text.trimmingCharacters(in: .whitespacesAndNewlines), step: { telling.yield($0) },
                        ask: { [weak self] question in await self?.asked(question, run: run) ?? .cancel }))
            } catch {
                outcome = .failure(error)
            }
            telling.finish()
            await consumer.value
            await self?.ended(outcome, run: run)
        }
        await withCheckedContinuation { shown = $0 }
    }

    /// A new code in place of one that expired or was spent. Ignored while a restore is under way.
    public func newCode() async {
        await start()
    }

    /// The app is in front again after it was in the background, where iOS may have ended the listening: a code
    /// still shown, or one whose listening was lost before any device connected (iOS may report that before the
    /// app is in front), is replaced by a new one.
    public func cameBackFromBackground() async {
        switch state {
        case .showing: await start()
        case .failed(.lost) where failedListening: await start()
        default: return
        }
    }

    /// Ends the move: the engine tells the other device when connected. While the owner is asked, nothing is
    /// restored; a restore under way is finished.
    public func cancel() {
        guard state != .restoring else { return }
        stop()
    }

    /// The owner tapped the button: the engine asks each difference in turn (over the restoring screen), then
    /// brings what came here and tells the other device. Only while the other device still waits: once it left,
    /// nothing is restored.
    public func restoreChosen() async {
        guard case .choosing = state, setup.bringHere() else { return }
        state = .restoring
    }

    private func stop() {
        run += 1
        if let move { stoppedMove = move }
        move?.cancel()
        move = nil
        setup.endQuestions()
        settled()
    }

    private func stepped(_ step: SetupStep, run: Int) {
        guard self.run == run else { return }
        switch step {
        case .code(let code):
            state = .showing(code, expires: now().addingTimeInterval(Self.seconds(codeLife)))
            settled()
        case .connected:
            connected = true
            switch state {
            case .showing, .connecting: state = .waiting
            default: break
            }
        case .finding(let device):
            if scanning, case .connecting = state { state = .connecting(device: device) }
        case .sent:
            return
        }
    }

    private func asked(_ question: SetupQuestion, run: Int) async -> SetupAnswer {
        guard self.run == run else { return .cancel }
        if question.kind == .list {
            connected = true
            origin = SetupOrigin(device: question.device, created: question.created)
            state = .choosing(SetupPreview(question))
            settled()
        }
        return await setup.choose(question)
    }

    private func ended(_ outcome: Result<SetupPairing, ClientError>, run: Int) async {
        guard self.run == run else { return }
        move = nil
        switch outcome {
        case .success(let pairing):
            let report = pairing.report ?? SetupReport()
            setup.endQuestions()
            if origin == nil { origin = SetupOrigin(device: pairing.device, created: nil) }
            state = .report(report)
            settled()
            // Told before the Contacts and notifications asks, as the engine told the other device.
            let asked = await setup.askForPhoneContacts(report)
            if self.run == run, case .report = state { state = .report(asked) }
            await setup.askForNotices(after: asked)
            // The accounts were added whatever this screen shows now: the app reads them.
            if report.changedAnything { await restored() }
        case .failure(let error):
            setup.endQuestions()
            let failure =
                scanning ? Self.scanFailure(error, connected: connected) : Self.failure(error, connected: connected)
            failedListening = !connected && !scanning
            state = .failed(failure)
            settled()
        }
    }

    /// Why a move failed, on the side that showed the code: before a device connected, a code that ran out is
    /// expired; after, the link is lost.
    static func failure(_ error: ClientError, connected: Bool) -> Failure {
        switch error.setupFailure {
        case .timedOut?: connected ? .lost : .expired
        case .spent?: .spent
        case .handshakeFailed?: .handshake
        case .noNeighbours?: .cannotListen
        case .stopped?: .stopped
        case .unsupported?: .newerVersion
        default: .lost
        }
    }

    /// Why a move failed on the side that scanned the code: a code that is not one to bring a setup with, the
    /// device not found, or (once connected) as on the side that showed it.
    static func scanFailure(_ error: ClientError, connected: Bool) -> Failure {
        switch error.setupFailure {
        case .notACode?: return .notACode
        case .newerCode?: return .newerCode
        case .notThisWay?: return .receivesToo
        case .handshakeFailed?: return .handshake
        default: break
        }
        return connected ? failure(error, connected: true) : .notFound
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let (seconds, attoseconds) = duration.components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}

/// The device a setup came from, by the name it gave (cleaned; possibly ""), and when it was made there.
public struct SetupOrigin: Sendable, Equatable {
    public var device: String
    public var created: Date?

    public init(device: String, created: Date?) {
        self.device = device
        self.created = created
    }
}
