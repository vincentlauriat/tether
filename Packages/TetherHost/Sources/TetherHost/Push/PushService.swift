import Foundation
#if canImport(os)
import os
#endif
import TetherCore

/// One device's APNs registration, as `devices.json` keeps it (`docs/contracts/host-storage.md` §4).
public struct PushRegistration: Sendable, Equatable, Codable {
    /// Lowercase hex APNs device token.
    public var token: String
    public var environment: PushEnvironment
    /// The app's bundle id: `apns-topic`.
    public var bundleID: String
    public var registeredAt: Date
    /// Set when APNs said the token is dead; the device is then not reachable by push until it registers again.
    public var invalidAt: Date?

    public init(token: String, environment: PushEnvironment, bundleID: String, registeredAt: Date,
                invalidAt: Date? = nil) {
        self.token = token
        self.environment = environment
        self.bundleID = bundleID
        self.registeredAt = registeredAt
        self.invalidAt = invalidAt
    }

    enum CodingKeys: String, CodingKey {
        case token, environment
        case bundleID = "bundle_id"
        case registeredAt = "registered_at"
        case invalidAt = "invalid_at"
    }

    /// Shortest and longest token accepted, in bytes (APNs tokens are 32 bytes today; Apple says not to assume it).
    static let tokenBytes = 16...200

    /// A registration from a device's `PushRegister`, or `nil` when a field is not acceptable: the token becomes a
    /// URL path segment and the bundle id the `apns-topic`, so both are checked strictly.
    public static func validated(_ message: PushRegister, at date: Date) -> PushRegistration? {
        let token = message.token.lowercased()
        guard token.utf8.count % 2 == 0, tokenBytes.contains(token.utf8.count / 2),
              token.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else { return nil }
        guard message.environment == .sandbox || message.environment == .production else { return nil }
        let bundle = message.bundleID
        guard bundle.hasPrefix(TetherConstants.bundlePrefix + "."), bundle.utf8.count <= 155,
              bundle.utf8.allSatisfy({ $0 == 0x2E || $0 == 0x2D || (0x30...0x39).contains($0)
                  || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }) else { return nil }
        return PushRegistration(token: token, environment: message.environment, bundleID: bundle, registeredAt: date)
    }
}

/// Sends the content-free alerts of AD-11 (the spine's `PushService` actor, AD-14).
///
/// Driven by the host's `SessionUpdate`s (the derived agent state, AD-12):
/// - `agent_state` → `waiting_for_approval`: an approval alert; → `waiting_for_input`: an input alert;
/// - `hook_silent: true`, or `state: exited` with reason `process_exited` and a non-zero `exit_code`: an error alert.
///
/// Each alert goes to every paired device with a valid token that has no live TSP connection (a connected app
/// already shows the change). The same session and kind is not pushed twice within `dedupeWindow`; a device gets
/// at most `rateLimit` pushes per `rateWindow`; `TooManyRequests` backs a device off for `throttleBackoff`; a dead
/// token is marked invalid in `devices.json`; a rejected provider key stops every push until a new import.
///
/// Decisions happen on the actor; the HTTP requests run in child tasks, so a slow APNs never delays the caller.
public actor PushService {
    public struct Policy: Sendable {
        public var dedupeWindow: TimeInterval = 30
        public var rateLimit = 6
        public var rateWindow: TimeInterval = 60
        public var throttleBackoff: TimeInterval = 60

        public init() {}
    }

    /// One alert handed to the transport (tests, metrics).
    public struct Dispatch: Sendable, Equatable {
        public var notification: APNsNotification
        public var target: PushTarget
    }

    public nonisolated let hostID: String
    private let devices: PairingStore
    private let credentialStore: APNsCredentialStore
    private let transport: any PushTransport
    private let clock: @Sendable () -> Date
    private let policy: Policy
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "push")

    private var credentials: APNsCredentials?
    private var keyRejected = false
    private var lastPushed: [String: Date] = [:]
    private var recent: [String: [Date]] = [:]
    private var backoffUntil: [String: Date] = [:]
    private var inFlight: [UInt64: Task<Void, Never>] = [:]
    private var nextTask: UInt64 = 0
    private var dispatched: [Dispatch] = []

    public init(hostID: String, devices: PairingStore, credentials: APNsCredentialStore, transport: any PushTransport,
                policy: Policy = Policy(), clock: @escaping @Sendable () -> Date = { Date() }) {
        self.hostID = hostID
        self.devices = devices
        credentialStore = credentials
        self.transport = transport
        self.policy = policy
        self.clock = clock
    }

    /// Loads the imported key, if any. An unreadable store leaves push not ready.
    public func start() async {
        do {
            credentials = try credentialStore.load()
        } catch {
            credentials = nil
            logger.error("APNs key not loaded: \(error.message, privacy: .public)")
        }
        keyRejected = false
        await transport.credentialsChanged(credentials)
        if credentials == nil { logger.info("push not configured: no APNs key imported") }
    }

    /// True when a key is imported and APNs has not rejected it: the Mac's "Push ready" row.
    public var isReady: Bool { credentials != nil && !keyRejected }

    /// `host.push_status`: not configured, ready, or rejected by APNs, with the (non-secret) key and team ids.
    public func status() -> (state: HostPushStatus.State, keyID: String?, teamID: String?) {
        guard let credentials else { return (.notConfigured, nil, nil) }
        return (keyRejected ? .rejected : .ready, credentials.keyID, credentials.teamID)
    }

    /// `host.key_import` (local socket) or `tether-push import-key`: validates and stores the key, then uses it.
    public func importKey(_ request: HostKeyImport) async throws(APNsCredentialError) {
        let imported = try credentialStore.importKey(teamID: request.teamID,
                                                     keyID: request.keyID, p8: request.privateKeyPEM)
        credentials = imported
        keyRejected = false
        await transport.credentialsChanged(imported)
        logger.info("APNs key imported (key id \(imported.keyID, privacy: .public))")
    }

    /// `PushRegister` from the paired remote device `deviceID`. Returns false when it was refused.
    @discardableResult
    public func register(deviceID: String, _ message: PushRegister) async -> Bool {
        guard let registration = PushRegistration.validated(message, at: clock()) else {
            logger.notice("PushRegister from device \(deviceID, privacy: .public) refused: invalid field")
            return false
        }
        do {
            return try await devices.registerPush(deviceID: deviceID, registration)
        } catch {
            logger.error("PushRegister from device \(deviceID, privacy: .public) not stored: \(error.message, privacy: .public)")
            return false
        }
    }

    /// Whether `deviceID` can currently be reached by push: a key is ready and its token is valid. Story 3's
    /// no-decision rule asks this for devices without a live connection.
    public func isReachable(deviceID: String) async -> Bool {
        guard isReady else { return false }
        return await devices.pushTargets().contains { $0.deviceID == deviceID }
    }

    /// The devices `isReachable` holds for (E03 story 3's no-decision rule).
    public func reachableDeviceIDs() async -> Set<String> {
        guard isReady else { return [] }
        return Set(await devices.pushTargets().map(\.deviceID))
    }

    /// One `SessionUpdate`, with the devices that have a live TSP connection.
    public func sessionUpdated(_ update: SessionUpdate, connectedDevices: Set<String>) async {
        guard let kind = Self.alertKind(for: update) else { return }
        await notify(kind, sessionID: update.sessionID, requestID: nil, connectedDevices: connectedDevices)
    }

    /// The alert a `SessionUpdate` calls for, if any.
    public static func alertKind(for update: SessionUpdate) -> PushAlertKind? {
        if update.agentState == .waitingForApproval { return .approval }
        if update.agentState == .waitingForInput { return .waitingForInput }
        if update.hookSilent == true { return .error }
        if update.state == .exited, update.exitReason == .processExited, let code = update.exitCode, code != 0 {
            return .error
        }
        return nil
    }

    /// Pushes `kind` for `sessionID` to every reachable device without a live connection.
    public func notify(_ kind: PushAlertKind, sessionID: WireID, requestID: WireID?,
                       connectedDevices: Set<String>) async {
        guard isReady else { return }
        let now = clock()
        let key = "\(kind.rawValue).\(sessionID.string)"
        if let last = lastPushed[key], now.timeIntervalSince(last) < policy.dedupeWindow { return }
        lastPushed[key] = now
        lastPushed = lastPushed.filter { now.timeIntervalSince($0.value) < policy.dedupeWindow }
        let targets = await devices.pushTargets()
        let notification = APNsNotification(kind: kind, hostID: hostID, sessionID: sessionID, requestID: requestID,
                                            expiration: now.addingTimeInterval(kind.lifetime))
        for target in targets where !connectedDevices.contains(target.deviceID) {
            if let until = backoffUntil[target.deviceID], now < until { continue }
            let window = (recent[target.deviceID] ?? []).filter { now.timeIntervalSince($0) < policy.rateWindow }
            guard window.count < policy.rateLimit else {
                recent[target.deviceID] = window
                logger.notice("push to device \(target.deviceID, privacy: .public) dropped: rate limit")
                continue
            }
            recent[target.deviceID] = window + [now]
            send(notification, to: target)
        }
    }

    private func send(_ notification: APNsNotification, to target: PushTarget) {
        dispatched.append(Dispatch(notification: notification, target: target))
        if dispatched.count > 256 { dispatched.removeFirst(dispatched.count - 256) }
        nextTask += 1
        let id = nextTask
        let transport = transport
        inFlight[id] = Task {
            let result = await transport.deliver(notification, to: target)
            await self.finished(id, result, target)
        }
    }

    private func finished(_ id: UInt64, _ result: PushDeliveryResult, _ target: PushTarget) async {
        inFlight[id] = nil
        guard case .answered(let outcome) = result else {
            logger.notice("push to device \(target.deviceID, privacy: .public) not delivered")
            return
        }
        switch outcome {
        case .delivered:
            logger.debug("push delivered to device \(target.deviceID, privacy: .public)")
        case .deadToken(let reason):
            logger.notice("APNs: \(reason, privacy: .public) for device \(target.deviceID, privacy: .public)")
            do {
                try await devices.invalidatePush(deviceID: target.deviceID, token: target.token, at: clock())
            } catch {
                logger.error("could not mark the push token invalid: \(error.message, privacy: .public)")
            }
        case .providerKeyRejected(let reason):
            keyRejected = true
            logger.error("APNs rejected the provider key (\(reason, privacy: .public)); push stopped until a new import")
        case .throttled:
            backoffUntil[target.deviceID] = clock().addingTimeInterval(policy.throttleBackoff)
            logger.notice("APNs: TooManyRequests for device \(target.deviceID, privacy: .public); backing off")
        case .tooManyProviderTokenUpdates:
            logger.error("APNs: TooManyProviderTokenUpdates")
        case .expiredProviderToken:
            logger.error("APNs: ExpiredProviderToken after a refresh")
        case .failed(let status, let reason):
            logger.notice("APNs answered \(status, privacy: .public) \(reason ?? "", privacy: .public)")
        }
    }

    /// Waits for every request in flight (tests, shutdown).
    public func drain() async {
        while let (_, task) = inFlight.first {
            await task.value
        }
    }

    /// The last 256 alerts handed to the transport (tests, metrics).
    public func dispatches() -> [Dispatch] {
        dispatched
    }
}
