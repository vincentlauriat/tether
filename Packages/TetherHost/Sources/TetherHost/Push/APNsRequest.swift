import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import TetherCore

/// What a push tells the owner (`docs/contracts/push-payload.md`). Each kind has one fixed alert text: a push never
/// carries a tool, command, path, project or session name (AD-11, INV-2).
public enum PushAlertKind: String, Sendable, CaseIterable {
    /// An Approval is pending (agent `waiting_for_approval`).
    case approval
    /// The agent asked a question (agent `waiting_for_input`).
    case waitingForInput = "waiting_for_input"
    /// The session hit the Error status: hook-silent, or a non-zero exit of its process.
    case error

    /// The alert body, a fixed string.
    public var body: String {
        switch self {
        case .approval: "A session needs your approval"
        case .waitingForInput: "A session is waiting for your input"
        case .error: "A session stopped with an error"
        }
    }

    /// `aps.interruption-level`: `time-sensitive` for approvals only (the app carries the entitlement).
    public var interruptionLevel: String {
        self == .approval ? "time-sensitive" : "active"
    }

    /// `apns-priority`: 10 (send now) for what blocks the agent, 5 (power-considerate) for errors.
    public var priority: Int {
        self == .error ? 5 : 10
    }

    /// How long APNs keeps the alert for an offline device; past it the moment is stale.
    public var lifetime: TimeInterval {
        self == .error ? 3600 : 600
    }
}

/// Where a push goes: one device's token, as `PushRegister` gave it.
public struct PushTarget: Sendable, Equatable {
    public var deviceID: String
    /// Hex APNs device token.
    public var token: String
    public var environment: PushEnvironment
    /// `apns-topic`.
    public var bundleID: String

    public init(deviceID: String, token: String, environment: PushEnvironment, bundleID: String) {
        self.deviceID = deviceID
        self.token = token
        self.environment = environment
        self.bundleID = bundleID
    }
}

/// One content-free alert (AD-11).
public struct APNsNotification: Sendable, Equatable {
    public var kind: PushAlertKind
    /// The opaque host id: `aps.thread-id`, so the iPhone groups a host's alerts.
    public var hostID: String
    /// The opaque session reference the app opens.
    public var sessionID: WireID
    /// The opaque Approval id, when the broker raised one (story 3).
    public var requestID: WireID?
    /// When APNs stops trying to deliver it.
    public var expiration: Date

    public init(kind: PushAlertKind, hostID: String, sessionID: WireID, requestID: WireID? = nil, expiration: Date) {
        self.kind = kind
        self.hostID = hostID
        self.sessionID = sessionID
        self.requestID = requestID
        self.expiration = expiration
    }

    /// `apns-collapse-id`: one alert per session and kind on the device (≤ 64 bytes).
    public var collapseID: String { "\(kind.rawValue).\(sessionID.string)" }

    /// The JSON body, keys sorted. Only fixed strings and opaque ids.
    public func payload() -> Data {
        var tether: [String: Any] = ["kind": kind.rawValue, "session_id": sessionID.string]
        if let requestID { tether["request_id"] = requestID.string }
        let object: [String: Any] = [
            "aps": [
                "alert": ["body": kind.body],
                "interruption-level": kind.interruptionLevel,
                "sound": "default",
                "thread-id": hostID,
            ],
            "tether": tether,
        ]
        // Only strings and dictionaries above: serialization cannot fail.
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            ?? Data()
    }
}

/// The two APNs endpoints (AD-19: the host's only outbound destinations).
public enum APNsEndpoint {
    public static let production = URL(string: "https://api.push.apple.com")!
    public static let sandbox = URL(string: "https://api.sandbox.push.apple.com")!

    /// Every host a push may reach.
    public static let allowedHosts: Set<String> = ["api.push.apple.com", "api.sandbox.push.apple.com"]

    /// The server of a token's environment; `nil` for an environment this build does not know.
    public static func base(for environment: PushEnvironment) -> URL? {
        switch environment {
        case .production: production
        case .sandbox: sandbox
        default: nil
        }
    }

    /// The HTTP/2 request for `notification` to `target`, or `nil` for an unknown environment.
    public static func request(for notification: APNsNotification, to target: PushTarget, providerToken: String)
        -> URLRequest? {
        guard let base = base(for: target.environment) else { return nil }
        var request = URLRequest(url: base.appending(path: "3/device/\(target.token)"))
        request.httpMethod = "POST"
        request.setValue("bearer \(providerToken)", forHTTPHeaderField: "authorization")
        request.setValue("alert", forHTTPHeaderField: "apns-push-type")
        request.setValue(target.bundleID, forHTTPHeaderField: "apns-topic")
        request.setValue(String(notification.kind.priority), forHTTPHeaderField: "apns-priority")
        request.setValue(String(Int64(notification.expiration.timeIntervalSince1970.rounded(.down))),
                         forHTTPHeaderField: "apns-expiration")
        request.setValue(notification.collapseID, forHTTPHeaderField: "apns-collapse-id")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = notification.payload()
        return request
    }
}

/// What an APNs answer means for Tether (Apple, "Handling notification responses from APNs").
public enum APNsOutcome: Sendable, Equatable {
    case delivered
    /// `BadDeviceToken`, `Unregistered`, `ExpiredToken`, `DeviceTokenNotForTopic`: the token is dead; never retry.
    case deadToken(String)
    /// `ExpiredProviderToken`: mint a fresh JWT and retry once.
    case expiredProviderToken
    /// `InvalidProviderToken`, `BadEnvironmentKeyIdInToken`, `UnrelatedKeyIdInToken`, `MissingProviderToken`: the key
    /// or ids are wrong; stop until the owner imports a key again.
    case providerKeyRejected(String)
    /// `TooManyProviderTokenUpdates`: keep the current JWT; no retry.
    case tooManyProviderTokenUpdates
    /// `TooManyRequests`: back this device off.
    case throttled
    /// Anything else (other 4xx, 5xx); not retried in v1.
    case failed(status: Int, reason: String?)

    public static func classify(status: Int, body: Data) -> APNsOutcome {
        if status == 200 { return .delivered }
        let reason = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["reason"] as? String
        switch reason {
        case "BadDeviceToken", "Unregistered", "ExpiredToken", "DeviceTokenNotForTopic":
            return .deadToken(reason!)
        case "ExpiredProviderToken":
            return .expiredProviderToken
        case "InvalidProviderToken", "BadEnvironmentKeyIdInToken", "UnrelatedKeyIdInToken", "MissingProviderToken":
            return .providerKeyRejected(reason!)
        case "TooManyProviderTokenUpdates":
            return .tooManyProviderTokenUpdates
        case "TooManyRequests":
            return .throttled
        default:
            // A 410 without a body still means the token is gone for the topic.
            if status == 410 { return .deadToken(reason ?? "Unregistered") }
            return .failed(status: status, reason: reason)
        }
    }
}
