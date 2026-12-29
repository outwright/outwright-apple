// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Darwin
import Foundation
import OutwrightClient
import OutwrightClientFakes
import OutwrightHandover
import SwiftUI
import Synchronization
import Testing

@testable import OutwrightUI

private let support = URL(fileURLWithPath: "/Users/owner/Library/Application Support")
private let helpers = URL(fileURLWithPath: "/Applications/Outwright.app/Contents/Helpers")
private let built = "/work/outwright/.build/agent/Helpers/outwrightd"

@MainActor private final class StubScreens: ProtectionUI {
    let protection: String
    init(_ raw: String) { protection = raw }
    func compose(
        recipients: [MailAddress], account: EngineAccount, original: OriginalProtection?, ownerLock: Bool?,
        ownerSign: Bool?
    ) async -> ComposeProtection { ComposeProtection(lockOn: false, mustAsk: false, recipients: [:]) }
    func keyImporter(for address: String, account: EngineAccount?, changed: @escaping ProtectionChanged) -> AnyView { AnyView(EmptyView()) }
    func readingMarks(
        _ found: MessageProtection, sender: MailAddress, reverify: @escaping @MainActor () async -> Void
    ) -> AnyView { AnyView(EmptyView()) }
    func personSection(for address: String, changed: @escaping ProtectionChanged) -> AnyView { AnyView(EmptyView()) }
    func accountSetup(for account: EngineAccount, changed: @escaping ProtectionChanged) -> AnyView? { nil }
}

@MainActor private final class Restoring: FirstRunRestore {
    let body: @MainActor () async -> Bool
    init(_ body: @escaping @MainActor () async -> Bool) { self.body = body }
    func restore() async -> Bool { await body() }
    func screen(restored: Bool) -> AnyView { AnyView(EmptyView()) }
}

private final class Notes: AccountRemovalNotes {
    let note: AccountRemovalNote?
    init(_ note: AccountRemovalNote?) { self.note = note }
    func removal(of account: EngineAccount) async -> AccountRemovalNote? { note }
}

/// What starts the engine and keeps it: the lifecycle on the phone (a home another process holds,
/// the one-shot engine, suspending and resuming), the daemon on the Mac (found, started once,
/// found again after a restart), where the app and the daemon keep their files, what the launch
/// reads and removes, and what the app's modules and capabilities decide.
@MainActor @Suite struct AppHostScenarioTests {
    @Test(.scenario) func theLifecycleOnThePhone() async throws {
        try await step("a start on a home held elsewhere asks for it and is tried again until it is let go, or fails as held") {
            let asks = Asks()
            let starts = Starts(held: 3)
            _ = try await lifecycle(starts, asks: asks).connection()
            #expect(starts.made == 4 && asks.made == 3)
            let long = Starts(held: .max, takes: .milliseconds(20))
            await #expect(throws: EngineHostFailure.running) {
                _ = try await lifecycle(long, patience: .milliseconds(50)).connection()
            }
            #expect(long.made == 3)
        }
        try await step("a held home is taken when it is released, not by trying on") {
            let asks = Asks(releasesAtOnce: false)
            let starts = Starts(held: 1)
            let engine = lifecycle(starts, asks: asks)
            let connected = Task { try await engine.connection() }
            try await waitUntilAsync("the home wanted") { asks.made == 1 }
            #expect(starts.made == 1)
            asks.released()
            _ = try await finished(connected).get()
            #expect(starts.made == 2)
        }
        try await step("a resume on a home held elsewhere is tried again, asks for it, and fails as held when it takes too long") {
            let asks = Asks()
            let starts = Starts(held: 0, engine: MemoryEngine(heldResumes: 2))
            let engine = lifecycle(starts, asks: asks)
            _ = try await engine.connection()
            try await engine.suspend(grace: .zero)
            #expect(asks.letGoCount == 1, "the home is not wanted once suspended")
            try await engine.resume()
            #expect(starts.engine.resumes == 3 && !starts.engine.suspended && asks.made == 2)
            let clock = JumpClock()
            let long = Starts(held: 0, engine: MemoryEngine(heldResumes: .max, clock: clock), clock: clock)
            let slow = lifecycle(long, patience: .milliseconds(50))
            _ = try await slow.connection()
            try await slow.suspend(grace: .zero)
            await #expect(throws: EngineHostFailure.running) { try await slow.resume() }
        }
        try await step("a resume waits for a start under way, and a suspension ending after a new want leaves the want be") {
            let gate = TestGate()
            defer { gate.open() }
            let starts = Starts(held: 0, engine: MemoryEngine(suspendGate: gate))
            let engine = lifecycle(starts)
            try await engine.suspend(grace: .zero)
            let connected = Task { try await engine.connection() }
            try await waitUntil("the start at the gate") { gate.arrived == 1 }
            let resumed = Task { try await engine.resume() }
            try await waitUntilAsync("the resume under way") { await !engine.inBackground }
            gate.open()
            _ = try await finished(connected).get()
            try await finished(resumed).get()
            #expect(!starts.engine.suspended)

            let held = TestGate()
            defer { held.open() }
            let asks = Asks()
            let again = Starts(held: 0, engine: MemoryEngine(heldResumes: 1, suspendGate: held))
            let second = lifecycle(again, asks: asks)
            _ = try await second.connection()
            let ending = Task { try await second.suspend(grace: .zero) }
            try await waitUntil("the suspension at the gate") { held.arrived == 1 }
            try await second.resume()
            #expect(asks.made == 1)
            held.open()
            try await finished(ending).get()
            #expect(asks.letGoCount == 0)
        }
        try await step("a one-shot engine that does not open says why, and a resume ends an open one rather than waiting for it") {
            let failing = EngineLifecycle(
                start: { .success(MemoryEngine()) }, once: { .failure(EngineHostFailure(reason: "noHome")) })
            try await failing.suspend(grace: .zero)
            guard case .failed(let cause) = await failing.oneShot() else {
                Issue.record("the one-shot engine opened")
                return
            }
            #expect(cause == "noHome")
            let held = EngineLifecycle(start: { .success(MemoryEngine()) }, once: { .failure(.running) })
            try await held.suspend(grace: .zero)
            guard case .held = await held.oneShot() else {
                Issue.record("a held home was not held")
                return
            }
            let starts = Starts(held: 0)
            let oneShot = MemoryEngine()
            let engine = lifecycle(starts) { .success(oneShot) }
            _ = try await engine.connection()
            try await engine.suspend(grace: .zero)
            guard case .opened = await engine.oneShot() else {
                Issue.record("the one-shot engine did not open")
                return
            }
            let resumed = Task { try await engine.resume() }
            try await finished(resumed).get()
            #expect(oneShot.interrupted && oneShot.closed && !starts.engine.suspended)
        }
    }

    @Test(.scenario) func anEngineThatClosesItself() async throws {
        let pipes = [ScriptedEngine(), ScriptedEngine(), ScriptedEngine()]
        let engines = pipes.map { MemoryEngine(pipe: $0) }
        let left = Mutex(engines)
        let lifecycle = EngineLifecycle(
            start: {
                left.withLock { $0.isEmpty ? .failure(EngineHostFailure(reason: "none left")) : .success($0.removeFirst()) }
            }, once: { .failure(.running) })
        let app = AppModel(client: AppModel.engineClient(DeferredConnection(lifecycle)), host: lifecycle)
        await app.startEngine()
        #expect(app.engineStatus == .ready)

        try await step("in front, its pipe ending drops it and starts a new one, which the app speaks to") {
            await pipes[0].close()
            try await waitUntilAsync("a new engine answers") {
                await pipes[1].clientNames.count == 1 && app.engineStatus == .ready
            }
            #expect(engines[0].closed)
        }
        try await step("in the background it is dropped, and the next one starts at the return") {
            await app.sceneChanged(toActive: false).value
            await pipes[1].close()
            try await waitUntil("the closed engine is dropped") { engines[1].closed }
            #expect(await pipes[2].clientNames.isEmpty)
            await app.sceneChanged(toActive: true).value
            try await waitUntilAsync("a new engine answers") {
                await pipes[2].clientNames.count == 1 && app.engineStatus == .ready
            }
        }
    }

    @Test(.scenario) func theDaemonOnTheMac() async throws {
        func home() -> URL { URL(fileURLWithPath: "/tmp/ow-lc-\(UUID().uuidString.prefix(8))") }

        try await step("a held lifecycle starts no daemon, and a released one starts it once, however many ask at once") {
            let starter = DaemonStarter(home: home())
            let lifecycle = DaemonLifecycle(home: starter.home, start: starter.launch, patience: waitLimit)
            await lifecycle.hold(true)
            await #expect(throws: EngineHostFailure.self) { try await lifecycle.connection() }
            #expect(await starter.starts == 0)
            await lifecycle.hold(false)
            async let first = lifecycle.connection()
            async let second = lifecycle.connection()
            let (one, two) = try await (first, second)
            #expect(await starter.starts == 1)
            await one.close()
            await two.close()
            await starter.stopAll()
        }
        try await step("a daemon that already answers is connected to without starting one, and a restarted one is found again") {
            let running = DaemonStarter(home: home())
            try await running.start()
            let found = DaemonLifecycle(home: running.home, start: running.launch)
            let connection = try await found.connection()
            #expect(await running.starts == 1)
            await connection.close()
            await running.stopAll()

            let starter = DaemonStarter(home: home())
            let lifecycle = DaemonLifecycle(home: starter.home, start: starter.launch)
            let first = try await lifecycle.connection()
            await starter.stopAll()
            await #expect(throws: ClientError.closed) { while true { _ = try await first.read() } }
            let second = try await lifecycle.connection()
            #expect(await starter.starts == 2)
            await second.close()
            await starter.stopAll()
            try await lifecycle.suspend(grace: .seconds(1))
            try await lifecycle.resume()
        }
        try await step("a daemon that never answers, a start that fails and a home too long to bind fail without hanging") {
            await #expect(throws: EngineHostFailure.self) {
                _ = try await DaemonLifecycle(home: home(), start: {}, patience: .zero, retry: .milliseconds(10)).connection()
            }
            let refusal = EngineHostFailure(reason: "cannot launch")
            let failing = DaemonLifecycle(
                home: home(), start: { () async throws(EngineHostFailure) in throw refusal },
                patience: .seconds(5), retry: .milliseconds(10))
            await #expect(throws: refusal) { _ = try await failing.connection() }
            let starter = DaemonStarter(home: home())
            let long = URL(fileURLWithPath: "/tmp/" + String(repeating: "h", count: 120))
            await #expect(throws: EngineHostFailure.self) {
                _ = try await DaemonLifecycle(home: long, start: starter.launch).connection()
            }
            #expect(await starter.starts == 0)
        }
        try await step("the home is the daemon's own, and a shipped build takes no override from its environment") {
            #expect(DaemonLaunch.home(environment: [:], applicationSupport: support, overrides: true).path
                == "/Users/owner/Library/Application Support/Outwright")
            #expect(DaemonLaunch.home(environment: ["OUTWRIGHT_HOME": "/tmp/ow"], applicationSupport: support, overrides: true).path == "/tmp/ow")
            #expect(DaemonLaunch.home(environment: ["OUTWRIGHT_HOME": ""], applicationSupport: support, overrides: true).path
                == "/Users/owner/Library/Application Support/Outwright")
            let environment = ["OUTWRIGHT_HOME": "/tmp/ow", "OUTWRIGHT_DAEMON": built]
            #expect(DaemonLaunch.home(environment: environment, applicationSupport: support, overrides: false).path
                == "/Users/owner/Library/Application Support/Outwright")
            #expect(DaemonLaunch.overrides(build: "YES") && !DaemonLaunch.overrides(build: "NO"))
            #expect(!DaemonLaunch.overrides(build: nil) && !DaemonLaunch.overrides(build: ""))
        }
        try await step("the bundled helper is started with the daemon's home, a development run starts the daemon it is given, and none is none") {
            let tmp = URL(fileURLWithPath: "/tmp/ow")
            let bundled = try #require(DaemonLaunch.make(
                home: tmp, helpers: helpers, environment: ["OUTWRIGHT_DAEMON": built, "PATH": "/usr/bin"], overrides: true,
                runnable: { _ in true }))
            #expect(bundled.executable.path == helpers.appending(path: "outwrightd").path)
            #expect(bundled.environment["OUTWRIGHT_HOME"] == "/tmp/ow" && bundled.environment["PATH"] == "/usr/bin")
            let given = try #require(DaemonLaunch.make(
                home: tmp, helpers: nil, environment: ["OUTWRIGHT_DAEMON": built], overrides: true, runnable: { $0.path == built }))
            #expect(given.executable.path == built)
            #expect(DaemonLaunch.make(home: tmp, helpers: helpers, environment: [:], overrides: true, runnable: { _ in false }) == nil)
            #expect(DaemonLaunch.make(home: tmp, helpers: nil, environment: ["OUTWRIGHT_DAEMON": ""], overrides: true, runnable: { _ in true }) == nil)
            let shipped = try #require(DaemonLaunch.make(
                home: tmp, helpers: helpers, environment: ["OUTWRIGHT_DAEMON": built], overrides: false, runnable: { _ in true }))
            #expect(shipped.executable.path == helpers.appending(path: "outwrightd").path)
            #expect(DaemonLaunch.make(
                home: tmp, helpers: helpers, environment: ["OUTWRIGHT_DAEMON": built], overrides: false, runnable: { $0.path == built }) == nil)
        }
        try await step("the app's folder is never the daemon's home, hostile bundle ids give none, and it is made owner-only") {
            let folder = try #require(MacAppFolder.url(applicationSupport: support, bundleIdentifier: "org.example.outwright"))
            #expect(folder.path == "/Users/owner/Library/Application Support/org.example.outwright")
            for override in ["/tmp/ow", ""] {
                let moved = DaemonLaunch.home(environment: ["OUTWRIGHT_HOME": override], applicationSupport: support, overrides: true)
                #expect(folder.path != moved.path)
            }
            for id in ["", "Outwright", "outwright", "..", "../x", "a/b", ".", "a\u{0}b"] {
                #expect(MacAppFolder.url(applicationSupport: support, bundleIdentifier: id) == nil)
                #expect(MacAppFolder.make(applicationSupport: support, bundleIdentifier: id) == nil)
            }
            let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: base) }
            let made = try #require(MacAppFolder.make(applicationSupport: base, bundleIdentifier: "app.example.mac"))
            #expect(try FileManager.default.attributesOfItem(atPath: made.path)[.posixPermissions] as? Int == 0o700)
        }
    }

    @Test(.scenario) func whatTheLaunchReadsAndDecides() async throws {
        try await step("an install keeps one random id, and a kept value that is no id is replaced") {
            let defaults = freshDefaults()
            let id = InstallID.current(defaults)
            #expect(UUID(uuidString: id) != nil && id == id.lowercased() && InstallID.current(defaults) == id)
            #expect(InstallID.current(freshDefaults()) != id)
            defaults.set("not an id", forKey: InstallID.key)
            let replaced = InstallID.current(defaults)
            #expect(UUID(uuidString: replaced) != nil && InstallID.current(defaults) == replaced)
        }
        try await step("the launch cleans off the main thread and keeps what this launch wrote") {
            let onMain = Mutex<Bool?>(nil)
            await LaunchCleanup.start { onMain.withLock { $0 = Thread.isMainThread } }.value
            #expect(onMain.withLock { $0 } == false)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let old = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
            try Data([1]).write(to: old.appendingPathComponent("earlier.pdf"))
            try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: old.path)
            let launch = Date()
            let new = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
            try Data([2]).write(to: new.appendingPathComponent("now.pdf"))
            LaunchCleanup.removeEntries(of: [folder], before: launch)
            #expect(!FileManager.default.fileExists(atPath: old.path))
            #expect(FileManager.default.fileExists(atPath: new.appendingPathComponent("now.pdf").path))
        }
        try await step("launch hooks are found by name, a name that is no hook is ignored, and the sample model is made once") {
            let none = LaunchHookSet(named: [])
            #expect(none.clockOffset == 0 && none.sampleModel() == nil && !none.startsSample)
            #expect(LaunchHookSet(named: ["OutwrightTestHooks"]).clockOffset == 90)
            #expect(LaunchHookSet(named: ["NoSuchClass", "NSObject"]).clockOffset == 0)
            CountingSampleHooks.made = 0
            #expect(LaunchHookSet(named: ["OutwrightCountingSampleHooks"]).sampleModel() != nil)
            #expect(CountingSampleHooks.made == 1)
        }
        try await step("protection screens are picked by id, the first for none, and a removal note comes from every module") {
            let a = StubScreens("a")
            let b = StubScreens("b")
            var modules = Modules()
            modules.protectionScreens = [a, b]
            #expect(modules.screens(for: "b") === b && modules.screens(for: nil) === a && modules.screens(for: "c") == nil)
            #expect(Modules().screens(for: nil) == nil)
            let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
            defer { world.close() }
            world.app.modules.removalNotes = [Notes(.note("first")), Notes(nil), Notes(.note("second"))]
            let account = try #require(world.app.engineAccounts.first)
            let lines = await world.app.settings.removalNotes(of: account).compactMap { note -> String? in
                if case .note(let line) = note { line } else { nil }
            }
            #expect(lines == ["first", "second"])
        }
        try await step("the first run restores without asking for an account when a module can, and asks when there is nothing") {
            let restoring = try await MailWorld.make()
            defer { restoring.close() }
            restoring.app.modules.firstRunRestore = Restoring {
                await restoring.mail.addAccount("anna@example.org")
                return true
            }
            restoring.app.appeared()
            #expect(!restoring.app.isAddingAccount && restoring.app.firstRunRestore == .restoring)
            await restoring.app.firstRunRestoreTask?.value
            #expect(!restoring.app.isAddingAccount && restoring.app.firstRunRestore == .restored)
            #expect(restoring.app.engineAccounts.map(\.address) == ["anna@example.org"])
            let nothing = try await MailWorld.make()
            defer { nothing.close() }
            nothing.app.modules.firstRunRestore = Restoring { false }
            nothing.app.appeared()
            await nothing.app.firstRunRestoreTask?.value
            #expect(nothing.app.isAddingAccount && nothing.app.firstRunRestore == nil)
        }
        try await step("capabilities decide the camera, the handover, and whether push is registered at all") {
            #expect(CameraAccess.known(hasCamera: false, status: .authorized) == .absent)
            #expect(CameraAccess.known(hasCamera: true, status: .authorized) == .allowed)
            #expect(CameraAccess.known(hasCamera: true, status: .denied) == .refused)
            #expect(CameraAccess.known(hasCamera: true, status: .restricted) == .refused)
            #expect(CameraAccess.known(hasCamera: true, status: .notDetermined) == nil)

            let phoneReader = CountingReader()
            let phone = try await MailWorld.make { app in app.handover.reader = phoneReader }
            defer { phone.close() }
            #expect(phone.app.capabilities == .phone)
            await phone.app.handover.run()
            #expect(phoneReader.count > 0)
            await phone.app.push.pushTokenArrived(Data([1, 2, 3]))
            #expect(await phone.commands("push.token").count == 1)

            let macReader = CountingReader()
            let mac = try await MailWorld.make(starts: false) { app in
                app.capabilities = .mac
                app.handover.reader = macReader
            }
            defer { mac.close() }
            #expect(!mac.app.handover.outstanding && !mac.app.engineStartedAgainOnResume)
            await mac.app.startEngine()
            await mac.app.handover.run()
            #expect(macReader.count == 0)
            await mac.app.push.pushTokenArrived(Data([1, 2, 3]))
            #expect(await mac.app.push.renewPush() == false)
            await mac.app.push.renewPushIfDue()
            #expect(await mac.commands("push.token").isEmpty)
            #expect(await mac.commands("push.renew").isEmpty)
        }
        try await step("performance marks are made only where the build says, once for each content shown") {
            final class Marks { var all: [PerfMark] = [] }
            @MainActor func marker(_ setting: String?) -> (PerfMarker, Marks) {
                let marks = Marks()
                var info: [String: Any] = [:]
                if let setting { info["OutwrightPerfMarks"] = setting }
                return (PerfMarker(settings: BuildSettings(info: info)) { marks.all.append($0) }, marks)
            }
            for setting in [nil, "NO", ""] {
                let (off, marks) = marker(setting)
                off.shown(.list, content: "first page")
                #expect(marks.all.isEmpty)
            }
            let (on, marks) = marker("YES")
            on.shown(.list, content: "Inbox")
            on.shown(.list, content: "Inbox")
            on.shown(.message, content: "m1")
            on.shown(.message, content: "m1")
            on.shown(.list, content: "Archive")
            #expect(marks.all == [.list, .message, .list])
        }
    }
}
