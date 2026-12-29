// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Network

/// The direct setup move's discovery: this device advertised under a name at the engine's port,
/// and the other device found under its name and resolved to the hosts and port the engine connects
/// to. Resolving never connects: the showing device listens for the device that scans, and a
/// connection made only to learn the address would reach it first.
public final class BonjourNeighbours: @unchecked Sendable {
    /// An address of a device found: its name, host and port. A device may be found at several
    /// addresses, each given once, best first.
    public typealias Found = @Sendable (_ name: String, _ host: String, _ port: Int64) -> Void

    /// The service type the setup move is advertised under (engine platform.SetupService).
    static let type = "_outwright-setup._tcp."
    private let lock = NSLock()
    private var published: [String: NetService] = [:]
    private var browsers: [String: NWBrowser] = [:]
    /// The resolution under way or done for each browse, at most one: touched on the main queue.
    private var resolving: [String: NeighbourResolver] = [:]
    /// The resolutions of each browse that failed in a row: touched on the main queue.
    private var failures: [String: Int] = [:]
    private let queue = DispatchQueue(label: "app.outwright.engine.bonjour")

    public init() {}

    /// The type a service is browsed for: without the trailing dot of its DNS form.
    static func browseType(_ service: String) -> String {
        service.hasSuffix(".") ? String(service.dropLast()) : service
    }

    public func advertise(_ name: String?, port: Int64) throws(PlatformError) {
        guard let name, port > 0, port <= 65_535 else { throw PlatformError(text: "not a name and a port") }
        let number = Int32(truncatingIfNeeded: port)
        DispatchQueue.main.async {
            let service = NetService(domain: "local.", type: Self.type, name: name, port: number)
            service.includesPeerToPeer = true
            service.publish()
            self.lock.withLock { self.published[name] = service }
        }
    }

    public func stopAdvertising(_ name: String?) {
        guard let name else { return }
        DispatchQueue.main.async {
            let service = self.lock.withLock { self.published.removeValue(forKey: name) }
            service?.stop()
        }
    }

    /// Browses the setup type for the instance named service, as the setup file's format has it.
    public func browse(_ service: String?, found: @escaping Found) throws(PlatformError) {
        guard let service else { throw PlatformError(text: "no service") }
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: Self.browseType(Self.type), domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            for result in results {
                if case let .service(name, _, domain, _) = result.endpoint, name == service {
                    self?.resolve(service, domain: domain, found: found)
                }
            }
        }
        lock.withLock { browsers[service] = browser }
        browser.start(queue: queue)
    }

    public func stopBrowsing(_ service: String?) {
        guard let service else { return }
        lock.withLock { browsers.removeValue(forKey: service) }?.cancel()
        DispatchQueue.main.async {
            let resolver = self.lock.withLock {
                self.failures[service] = nil
                return self.resolving.removeValue(forKey: service)
            }
            resolver?.stop()
        }
    }

    /// Resolves the service by name to its addresses, on the main run loop as NetService needs, under
    /// the type it is advertised with (NetService wants its final period). A resolution that fails
    /// is tried again after a pause, a bounded number of times (`PlatformCodes.resolveRetry`): the
    /// browse does not change while it still lists the device, so it would not try again itself.
    private func resolve(_ name: String, domain: String, found: @escaping Found) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let browsing = self.lock.withLock { self.browsers[name] != nil && self.resolving[name] == nil }
            guard browsing else { return }
            let resolver = NeighbourResolver(
                service: NetService(domain: domain.isEmpty ? "local." : domain, type: Self.type, name: name),
                found: found
            ) { [weak self] failed in
                guard let self else { return }
                let pause: TimeInterval? = self.lock.withLock {
                    guard failed, self.browsers[name] != nil else {
                        self.failures[name] = nil
                        return nil
                    }
                    self.resolving[name] = nil
                    let count = (self.failures[name] ?? 0) + 1
                    self.failures[name] = count
                    return PlatformCodes.resolveRetry(afterFailures: count)
                }
                guard let pause else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + pause) { [weak self] in
                    self?.resolve(name, domain: domain, found: found)
                }
            }
            self.lock.withLock { self.resolving[name] = resolver }
            resolver.start()
        }
    }
}

/// One service resolved by NetService to every address it has, each given best first
/// (`PlatformCodes.neighbourAddresses`), without a connection to it. Used on the main queue only.
private final class NeighbourResolver: NSObject, NetServiceDelegate, @unchecked Sendable {
    private let service: NetService
    private let found: BonjourNeighbours.Found
    /// Called once it ends: true when nothing was resolved.
    private let ended: (Bool) -> Void
    private var given: Set<String> = []
    private var over = false

    init(service: NetService, found: @escaping BonjourNeighbours.Found, ended: @escaping (Bool) -> Void) {
        self.service = service
        self.found = found
        self.ended = ended
    }

    func start() {
        service.delegate = self
        service.includesPeerToPeer = true
        service.resolve(withTimeout: PlatformCodes.resolveTimeout)
    }

    func stop() {
        service.delegate = nil
        service.stop()
    }

    /// Addresses may come in more than once as they are found; each is given once.
    func netServiceDidResolveAddress(_ sender: NetService) {
        let addresses = PlatformCodes.neighbourAddresses(sender.addresses ?? [], zone: Self.interfaceName)
        for address in addresses where given.insert("\(address.host) \(address.port)").inserted {
            found(sender.name, address.host, Int64(address.port))
        }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        stop()
        end()
    }

    func netServiceDidStop(_ sender: NetService) {
        end()
    }

    private func end() {
        guard !over else { return }
        over = true
        ended(given.isEmpty)
    }

    /// The interface's name for an index ("en0"), nil when it has none.
    private static func interfaceName(_ index: UInt32) -> String? {
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
        guard if_indextoname(index, &name) != nil else { return nil }
        let text = String(bytes: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8)
        return text?.isEmpty ?? true ? nil : text
    }
}
