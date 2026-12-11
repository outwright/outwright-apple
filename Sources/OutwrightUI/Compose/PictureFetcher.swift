// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Fetches a picture from the web the owner pasted in a message, so it goes as the message's own
/// (as Apple Mail does): only over http or https, in a session that keeps nothing (no cookies, no
/// cache, no credentials), given 15 seconds and read no further than the limit.
enum PictureFetcher {
    static let timeout: TimeInterval = 15

    static func fetch(_ url: URL, limit: Int) async -> Result<Data, ComposeModel.AttachError> {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return .failure(.unreadable)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return .failure(.unreadable)
            }
            let expected = Int(clamping: response.expectedContentLength)
            if expected > limit { return .failure(.tooLarge) }
            var data = Data()
            data.reserveCapacity(min(max(expected, 0), limit))
            for try await byte in bytes {
                guard data.count < limit else { return .failure(.tooLarge) }
                data.append(byte)
            }
            return data.isEmpty ? .failure(.unreadable) : .success(data)
        } catch {
            return .failure(.unreadable)
        }
    }
}
