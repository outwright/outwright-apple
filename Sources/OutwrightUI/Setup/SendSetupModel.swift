// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import Observation
public import OutwrightClient

/// Sending the setup straight to another device, through the engine (`setup.send`): scan the code it
/// shows, connect and show the code typed there; then, moving the setup, confirm what goes, unlock and
/// send, or, adding the device to keeping on here, unlock and send.
@MainActor @Observable
public final class SendSetupModel {
    /// Why a scanned code is not one to send to.
    public enum Problem: Error, Sendable, Equatable {
        /// Not a pairing code.
        case notACode
        /// The other device sends too: it shows the code to send from, not to receive with.
        case sendsToo
        /// A code of a newer version of the app.
        case newerVersion
        /// A code of an older version of the app: the other device updates.
        case olderVersion
    }

    /// Why sending ended.
    public enum Failure: Error, Sendable, Equatable {
        /// The other device was not found: it is not nearby, or one of the two is not allowed on the local network.
        case notFound
        /// The other device does not hold the code scanned (or the link was tampered with).
        case handshake
        /// The other device cancelled.
        case stopped
        /// The connection dropped.
        case lost
        /// The other device stopped answering.
        case timedOut
        /// Something in the setup can never be sent (too large, or out of shape).
        case cannotBeMade
        /// A piece of the setup could not be read on this device right now (its keychain refused): worth trying
        /// again.
        case unavailable
        /// No device scanned the code shown here (`showCode`) in time.
        case expired
        /// This device could not listen on the local network for the device that scans the code shown here.
        case cannotListen
        /// The code typed on the other device was not the one shown here: nothing was sent.
        case wrongCode
    }

    public enum State: Sendable, Equatable {
        /// Waiting for a code: a scanned one, or (`showCode`) the one the engine makes.
        case scanning
        /// The code this device shows for the other device to scan (`showCode`), valid until `expires`.
        case showing(String, expires: Date)
        case wrongCode(Problem)
        /// Connecting to the device named in the code; possibly "".
        case connecting(device: String)
        /// Connected: the code to type on the other device; once it matched, adding a device asks the
        /// unlock over it, and moving the setup asks `confirm`.
        case confirmationCode(String)
        /// Moving the setup: what will be sent, to the device by the name it gave; possibly "".
        case confirm(device: String, items: [SetupItem])
        case sending
        /// The setup went: the other device restores it, possibly after asking its owner first.
        case waitingForReceiver
        /// The other device asks for its sign-in to the account to be approved on `page`, where the
        /// owner types `userCode` when the page does not carry it.
        case approving(account: String, page: URL, userCode: String)
        case sent(device: String)
        case failed(Failure)
    }

    public private(set) var state: State = .scanning
    /// The engine's code for why the move ended; nil while it did not end in an error.
    public private(set) var refusal: String?
    /// What would be sent, read without a secret (`loadItems`), for the screen before a code is scanned
    /// when moving the setup.
    public private(set) var items: [SetupItem] = []

    @ObservationIgnored private let client: EngineClient
    @ObservationIgnored private let unlock: any DeviceUnlock
    /// Answers the keeper's asks during a pairing (`SetupKeeping.asks`).
    @ObservationIgnored private let others: EngineClient.AskHandler?
    /// The owner declined another module's ask in the move under way.
    @ObservationIgnored private var declined = false
    /// The move running in the engine; cancelled, the engine ends it and tells the other device.
    @ObservationIgnored private var move: Task<Void, Never>?
    /// Each move's number: what an earlier one tells or ends with changes nothing.
    @ObservationIgnored private var run = 0
    /// Whether the other device connected in this move.
    @ObservationIgnored private var connected = false
    /// Resumed with the owner's answer to the send question, while the confirmation is up.
    @ObservationIgnored private var confirming: CheckedContinuation<SetupAnswer, Never>?
    /// Resumed once the move asks, or ended, for `scanned` to return.
    @ObservationIgnored private var settling: CheckedContinuation<Void, Never>?
    /// Whether this move shows a code (`showCode`) rather than follows a scanned one.
    @ObservationIgnored private var showingCode = false
    /// Whether sending adds the other device to what is kept here (asked when the engine asks to send);
    /// else it moves the setup there.
    @ObservationIgnored private let addsDevice: @MainActor () -> Bool
    @ObservationIgnored private let codeLife: Duration
    @ObservationIgnored private let now: @Sendable () -> Date
    /// Told how a move that reached its end did, for the usage statistics.
    @ObservationIgnored private let paired: @MainActor (UsagePairing.Outcome) -> Void

    /// `codeLife` is how long the engine keeps a code it showed (protocol.md: five minutes), counted
    /// from `now`.
    public init(
        client: EngineClient, unlock: any DeviceUnlock, addsDevice: @escaping @MainActor () -> Bool = { false },
        others: EngineClient.AskHandler? = nil, codeLife: Duration = .seconds(300),
        now: @escaping @Sendable () -> Date = Date.init,
        paired: @escaping @MainActor (UsagePairing.Outcome) -> Void = { _ in }
    ) {
        self.client = client
        self.unlock = unlock
        self.others = others
        self.addsDevice = addsDevice
        self.codeLife = codeLife
        self.now = now
        self.paired = paired
    }

    /// A model that goes mid-move ends it, and the engine tells the other device.
    deinit {
        move?.cancel()
    }

    public func loadItems() async {
        items = (try? await client.setupItems()) ?? []
    }

    /// Reads a code pasted as text (the Mac's `outwright setup pair` shows one) as a scanned one,
    /// without the white space a copy brings around it.
    public func pasted(_ text: String) async {
        await scanned(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Has the engine follow a scanned code: it finds the device, connects and shows the code to type
    /// there; a code that is not one to send to shows what is wrong. Returns once either shows (or the
    /// move failed). Ignored while a code is already followed.
    public func scanned(_ text: String) async {
        switch state {
        case .scanning, .wrongCode: break
        default: return
        }
        await begin(code: text)
    }

    /// Has the engine make a code for the other device to scan (a Mac has no scanner, so the phone scans
    /// it), and wait for that device; returns once the code shows (or the move failed). Ignored while a
    /// move is under way.
    public func showCode() async {
        guard state == .scanning, move == nil else { return }
        await begin(code: nil)
    }

    private func begin(code: String?) async {
        stop()
        connected = false
        showingCode = code == nil
        if code != nil { state = .connecting(device: "") }
        let run = run
        let client = client
        declined = false
        // Another module's ask the owner declined (the vault's signature of an add, which asks the
        // owner's presence) ends the move as the owner's own stop, not as a failure.
        let others = watched(self.others, run: run)
        let (steps, telling) = AsyncStream<SetupStep>.makeStream()
        // Every step told is taken before the end is: the end reads what the steps set.
        let consumer = Task { [weak self] in
            for await step in steps { self?.stepped(step, run: run) }
        }
        move = Task { [weak self] in
            let outcome: Result<SetupPairing, ClientError>
            do throws(ClientError) {
                outcome = .success(
                    try await client.sendSetup(
                        code: code, step: { telling.yield($0) },
                        ask: { [weak self] question in await self?.asked(question, run: run) ?? .cancel },
                        others: others))
            } catch {
                outcome = .failure(error)
            }
            telling.finish()
            await consumer.value
            await self?.ended(outcome, run: run)
        }
        await withCheckedContinuation { settling = $0 }
    }

    private func settled() {
        let waiting = settling
        settling = nil
        waiting?.resume()
    }

    private func stepped(_ step: SetupStep, run: Int) {
        guard self.run == run else { return }
        switch step {
        case .confirm, .approve, .approving:
            confirming(step)
        default:
            finding(step)
        }
    }

    /// A step before the devices know each other: the code shown here, the other device looked for and
    /// connected to, the setup gone.
    private func finding(_ step: SetupStep) {
        switch step {
        case .finding(let device):
            if case .connecting = state { state = .connecting(device: device) }
        case .connected:
            connected = true
            if case .showing = state { state = .connecting(device: "") }
        case .sent:
            if state == .sending { state = .waitingForReceiver }
        case .code(let code):
            guard showingCode else { return }
            state = .showing(code, expires: now().addingTimeInterval(Self.seconds(codeLife)))
            settled()
        case .confirm, .approve, .approving:
            return
        }
    }

    /// A step once connected: the code for the other device's owner to type, a sign-in to approve here.
    private func confirming(_ step: SetupStep) {
        switch step {
        case .confirm(let code):
            connected = true
            state = .confirmationCode(code)
            settled()
        case .approve(let page, let userCode, let account):
            state = .approving(account: account, page: page, userCode: userCode)
        default:
            return
        }
    }

    /// The engine's go-ahead once the code typed on the other device matched. Adding the device to what
    /// is kept, the setup goes: the code typed there was the one confirmation, and the vault's signature
    /// of the add, which comes before anything is sent, asks the owner's presence, so no unlock of its
    /// own is asked. Moving the setup, what will go is shown to confirm (`send`); the other device
    /// leaving while it is up ends the move.
    private func asked(_ question: SetupQuestion, run: Int) async -> SetupAnswer {
        guard self.run == run, question.kind == .send, confirming == nil else { return .cancel }
        connected = true
        guard addsDevice() else {
            state = .confirm(device: question.device, items: question.items)
            settled()
            return await withCheckedContinuation { confirming = $0 }
        }
        settled()
        state = .sending
        return .use
    }

    /// Moving the setup: unlocks, then has the engine send the setup and wait for the other device to
    /// restore it. A refused unlock stays on the confirmation and sends nothing; one that failed ends the
    /// move and says so.
    public func send() async {
        guard case .confirm = state, confirming != nil else { return }
        let run = run
        let unlocked = await unlock.unlock(reason: L10n.string("Unlock to move your accounts and keys."))
        guard self.run == run, case .confirm = state, let confirming else { return }
        switch unlocked {
        case .unlocked: break
        case .refused: return
        case .failed:
            stop()
            state = .failed(.unavailable)
            return
        }
        self.confirming = nil
        state = .sending
        confirming.resume(returning: .use)
    }

    private func ended(_ outcome: Result<SetupPairing, ClientError>, run: Int) async {
        guard self.run == run else { return }
        move = nil
        answerCancel()
        switch outcome {
        case .success(let pairing):
            state = .sent(device: pairing.device)
            paired(.listed)
        case .failure where declined:
            cancel()
        case .failure(let error):
            if case .engine(let code, _, _) = error { refusal = code }
            if let problem = Self.problem(error) {
                state = .wrongCode(problem)
            } else {
                let failure = Self.failure(
                    error, connected: connected, sending: state == .sending, showing: showingCode)
                state = .failed(failure)
                // Only a move that met the other device counts as a pairing.
                if connected { paired(failure == .wrongCode || failure == .stopped ? .stopped : .failed) }
            }
        }
        settled()
    }

    /// `handler` noting, for move `run`, an ask the owner declined.
    private func watched(_ handler: EngineClient.AskHandler?, run: Int) -> EngineClient.AskHandler? {
        guard let handler else { return nil }
        return { @Sendable [weak self] (ask: EngineAsk) async -> EngineAnswer? in
            let answer = await handler(ask)
            if answer == nil || answer?.text == "cancel" { await self?.noteDeclined(run: run) }
            return answer
        }
    }

    /// The owner declined another module's ask in this move.
    private func noteDeclined(run: Int) {
        if self.run == run { declined = true }
    }

    /// Ends the move and goes back to the scanner: the engine tells the other device when connected.
    /// What the move still tells finds it gone and changes nothing.
    public func cancel() {
        stop()
        state = .scanning
    }

    /// Back to the scanner after a wrong code or a failure.
    public func scanAgain() {
        cancel()
    }

    private func stop() {
        refusal = nil
        run += 1
        move?.cancel()
        move = nil
        answerCancel()
        settled()
    }

    /// A send question still open is answered cancel, so nothing waits on it.
    private func answerCancel() {
        let waiting = confirming
        confirming = nil
        waiting?.resume(returning: .cancel)
    }

    /// What is wrong with a code the engine refused before anything moved; nil for any other failure.
    static func problem(_ error: ClientError) -> Problem? {
        switch error.setupFailure {
        case .notACode?: .notACode
        case .newerCode?: .newerVersion
        case .olderCode?: .olderVersion
        case .notThisWay?: .sendsToo
        default: nil
        }
    }

    /// Why a move failed on the sending side: before the other device connected, it was not found.
    static func failure(_ error: ClientError, connected: Bool, sending: Bool, showing: Bool = false) -> Failure {
        let failure = error.setupFailure
        if failure == .handshakeFailed { return .handshake }
        if failure == .wrongCode { return .wrongCode }
        guard connected else { return showing ? shownCodeFailure(failure) : .notFound }
        switch failure {
        case .stopped?: return .stopped
        case .timedOut?: return .timedOut
        case .tooLarge?, .malformed?: return .cannotBeMade
        case .connectionLost?, .unsupported?: return .lost
        default: return sending ? .unavailable : .lost
        }
    }

    /// Why a move that showed a code ended before any device connected.
    private static func shownCodeFailure(_ failure: SetupFailure?) -> Failure {
        switch failure {
        case .timedOut?: .expired
        case .noNeighbours?: .cannotListen
        default: .lost
        }
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let (seconds, attoseconds) = duration.components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
