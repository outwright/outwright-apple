// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient

/// The connection to an engine reached behind it (the phone's engine starting, the Mac's daemon
/// being dialled or started): the client's first read or write waits for it, and an engine that
/// could not be reached ends them as a closed connection.
public final class DeferredConnection: EngineConnection {
    private let opened: Task<(any EngineConnection)?, Never>

    public init(_ host: any EngineHosting) {
        opened = Task { try? await host.connection() }
    }

    public func read() async throws(ClientError) -> Data {
        guard let connection = await opened.value else { throw .closed }
        return try await connection.read()
    }

    public func write(_ data: Data) async throws(ClientError) {
        guard let connection = await opened.value else { throw .closed }
        try await connection.write(data)
    }

    public func close() async {
        await opened.value?.close()
    }
}
