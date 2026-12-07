import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(os)
import os
#endif
import Synchronization
import TetherCore

/// Sends one HTTP request to APNs. The real client is `URLSessionAPNsClient`; tests inject a fake.
public protocol APNsHTTPClient: Sendable {
    /// Sends `request`; returns the HTTP status and the response body.
    func send(_ request: URLRequest) async throws -> (status: Int, body: Data)
    /// Drops the open connections (a new key must not reuse a connection that saw the old `kid`).
    func reset()
}

/// Refused before anything left the host.
public struct APNsDestinationRefused: Error, Sendable, Equatable {
    public var host: String?
}

/// The real client: one reused ephemeral `URLSession`, so every push to a server rides one HTTP/2 connection (AD-11).
/// No cookies, no cache, no credential storage; it refuses any host but the two APNs servers (AD-19).
public final class URLSessionAPNsClient: APNsHTTPClient {
    private let session: Mutex<URLSession>

    public init() {
        session = Mutex(Self.makeSession())
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        #if !canImport(FoundationNetworking)
        configuration.waitsForConnectivity = false
        #endif
        configuration.httpMaximumConnectionsPerHost = 1
        return URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        guard request.url?.scheme == "https", let host = request.url?.host(),
              APNsEndpoint.allowedHosts.contains(host) else {
            throw APNsDestinationRefused(host: request.url?.host())
        }
        let session = session.withLock { $0 }
        let (data, response) = try await session.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    public func reset() {
        let old = session.withLock { session in
            let old = session
            session = Self.makeSession()
            return old
        }
        old.finishTasksAndInvalidate()
    }
}

/// The push sender seam of AD-11: the direct-APNs implementation is the only one in v1; a self-hosted relay would be
/// another conformance.
public protocol PushTransport: Sendable {
    /// Delivers one alert to one device.
    func deliver(_ notification: APNsNotification, to target: PushTarget) async -> PushDeliveryResult
    /// The owner imported a key (or none is left): forget the cached JWT and the open connections.
    func credentialsChanged(_ credentials: APNsCredentials?) async
}

/// The result of one delivery.
public enum PushDeliveryResult: Sendable, Equatable {
    /// APNs answered; see `APNsOutcome`.
    case answered(APNsOutcome)
    /// No key was imported: nothing was sent.
    case notConfigured
    /// The request did not get an answer (offline, timeout, refused destination).
    case unreachable
}

/// Direct APNs (AD-11): signs with the owner's `.p8` key through `APNsTokenCache` and sends over `APNsHTTPClient`.
public actor DirectAPNsTransport: PushTransport {
    private let client: any APNsHTTPClient
    private let clock: @Sendable () -> Date
    private var credentials: APNsCredentials?
    private var tokens = APNsTokenCache()
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "push")

    public init(client: any APNsHTTPClient = URLSessionAPNsClient(), credentials: APNsCredentials?,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client
        self.credentials = credentials
        self.clock = clock
    }

    /// When the cached provider token was minted (tests).
    public var tokenIssuedAt: Date? { tokens.issuedAt }

    public func credentialsChanged(_ credentials: APNsCredentials?) {
        self.credentials = credentials
        tokens.reset()
        client.reset()
    }

    public func deliver(_ notification: APNsNotification, to target: PushTarget) async -> PushDeliveryResult {
        guard credentials != nil else { return .notConfigured }
        let first = await attempt(notification, to: target)
        guard case .answered(.expiredProviderToken) = first else { return first }
        guard tokens.expire(now: clock()) else {
            logger.notice("APNs said the provider token expired, but it is younger than 20 minutes; not re-minted")
            return first
        }
        return await attempt(notification, to: target)
    }

    private func attempt(_ notification: APNsNotification, to target: PushTarget) async -> PushDeliveryResult {
        guard let credentials else { return .notConfigured }
        let providerToken: String
        do {
            providerToken = try tokens.token(for: credentials, now: clock())
        } catch {
            logger.error("could not sign the APNs provider token")
            return .unreachable
        }
        guard let request = APNsEndpoint.request(for: notification, to: target, providerToken: providerToken) else {
            logger.error("push environment \(target.environment.rawValue, privacy: .public) is unknown; not sent")
            return .unreachable
        }
        do {
            let (status, body) = try await client.send(request)
            return .answered(APNsOutcome.classify(status: status, body: body))
        } catch {
            logger.notice("APNs request to \(target.environment.rawValue, privacy: .public) got no answer")
            return .unreachable
        }
    }
}

/// Smoke runs and e2es only (`tetherd --push-record FILE`): appends each alert it would send as one JSON line
/// (`device_id`, `token`, `environment`, `bundle_id`, `collapse_id`, `payload`) and answers `delivered`. Nothing
/// leaves the host, so a throwaway key and a simulator token never reach Apple.
public actor RecordingPushTransport: PushTransport {
    private let file: URL
    private var credentials: APNsCredentials?

    public init(file: URL) {
        self.file = file
    }

    public func credentialsChanged(_ credentials: APNsCredentials?) {
        self.credentials = credentials
    }

    public func deliver(_ notification: APNsNotification, to target: PushTarget) async -> PushDeliveryResult {
        guard credentials != nil else { return .notConfigured }
        let payload = (try? JSONSerialization.jsonObject(with: notification.payload())) ?? [:]
        let line: [String: Any] = ["device_id": target.deviceID, "token": target.token,
                                   "environment": target.environment.rawValue, "bundle_id": target.bundleID,
                                   "collapse_id": notification.collapseID, "payload": payload]
        guard var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else {
            return .unreachable
        }
        data.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: file)
        }
        return .answered(.delivered)
    }
}
