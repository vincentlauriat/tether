import Foundation

// host.* payloads (0x0100–0x01FF): local Mac UI control over the Unix socket only (AD-3).
// Every request carries `request_id`; the host answers with the matching response or with
// `Error{ref: request_id}`. Field sets are minimal and may grow with optional keys within v1.

/// Payload of the `host.*` messages that carry only a request id:
/// `host.pairing_issue`, `host.pairing_cancel`, `host.device_list`, `host.settings_get` and `host.ok`.
public struct HostRequest: Sendable, Equatable, Codable {
    public var requestID: WireID

    public init(requestID: WireID) {
        self.requestID = requestID
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
    }
}

/// `host.key_import`: hand the APNs `.p8` key to the daemon, which stores it in the Keychain.
/// The key is never logged.
public struct HostKeyImport: Sendable, Equatable, Codable {
    public var requestID: WireID
    public var keyID: String
    public var teamID: String
    public var privateKeyPEM: String

    public init(requestID: WireID, keyID: String, teamID: String, privateKeyPEM: String) {
        self.requestID = requestID
        self.keyID = keyID
        self.teamID = teamID
        self.privateKeyPEM = privateKeyPEM
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case keyID = "key_id"
        case teamID = "team_id"
        case privateKeyPEM = "private_key_pem"
    }
}

// The key never reaches a log through string interpolation (INV-8).
extension HostKeyImport: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { "HostKeyImport(key_id: \(keyID), team_id: \(teamID), private_key_pem: redacted)" }
    public var debugDescription: String { description }
}

/// `host.pairing_issued`: the pairing URI to render as a QR code.
public struct HostPairingIssued: Sendable, Equatable, Codable {
    public var requestID: WireID
    /// `tether://pair?...` (see `pairing-v1.md`).
    public var uri: String
    /// Unix ms.
    public var expiresAt: Int64

    public init(requestID: WireID, uri: String, expiresAt: Int64) {
        self.requestID = requestID
        self.uri = uri
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case uri
        case expiresAt = "expires_at"
    }
}

/// One paired device in `host.devices`.
public struct PairedDeviceInfo: Sendable, Equatable, Codable {
    public var deviceID: String
    public var name: String
    /// Unix ms.
    public var pairedAt: Int64
    /// Unix ms.
    public var lastSeenAt: Int64?

    public init(deviceID: String, name: String, pairedAt: Int64, lastSeenAt: Int64? = nil) {
        self.deviceID = deviceID
        self.name = name
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
    }

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case name
        case pairedAt = "paired_at"
        case lastSeenAt = "last_seen_at"
    }
}

/// `host.devices`: answer to `host.device_list`.
public struct HostDevices: Sendable, Equatable, Codable {
    public var requestID: WireID
    public var devices: [PairedDeviceInfo]

    public init(requestID: WireID, devices: [PairedDeviceInfo]) {
        self.requestID = requestID
        self.devices = devices
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case devices
    }
}

/// `host.device_revoke`: delete a pairing and close that device's connections.
public struct HostDeviceRevoke: Sendable, Equatable, Codable {
    public var requestID: WireID
    public var deviceID: String

    public init(requestID: WireID, deviceID: String) {
        self.requestID = requestID
        self.deviceID = deviceID
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case deviceID = "device_id"
    }
}

/// `host.session_focus`: the Mac app tells the host whether a session's window is focused. While it is, the host
/// answers that session's permission requests with no decision, so the Mac's own terminal shows the prompt (AD-10).
public struct HostSessionFocus: Sendable, Equatable, Codable {
    public var requestID: WireID
    public var sessionID: WireID
    public var focused: Bool

    public init(requestID: WireID, sessionID: WireID, focused: Bool) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.focused = focused
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case sessionID = "session_id"
        case focused
    }
}

/// `host.settings_set` (changed keys only) and `host.settings` (full settings after the change).
public struct HostSettingsPayload: Sendable, Equatable, Codable {
    public var requestID: WireID
    /// `host.json` keys; the schema belongs to `docs/contracts/host-storage.md`.
    public var settings: [String: JSONValue]

    public init(requestID: WireID, settings: [String: JSONValue]) {
        self.requestID = requestID
        self.settings = settings
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case settings
    }
}

/// `host.push_status`: answer to `host.push_status_get` — whether the host can send iPhone alerts (E03 story 4), so
/// the Mac's Settings → Notifications reads "Push ready" again after a relaunch. Key and team ids are not secret.
public struct HostPushStatus: Sendable, Equatable, Codable {
    /// Open wire value (must-ignore): `not_configured`, `ready`, `rejected` (APNs refused the key; import again).
    public struct State: RawRepresentable, Sendable, Hashable, Codable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let notConfigured = State(rawValue: "not_configured")
        public static let ready = State(rawValue: "ready")
        public static let rejected = State(rawValue: "rejected")
    }

    public var requestID: WireID
    public var state: State
    public var keyID: String?
    public var teamID: String?

    public init(requestID: WireID, state: State, keyID: String? = nil, teamID: String? = nil) {
        self.requestID = requestID
        self.state = state
        self.keyID = keyID
        self.teamID = teamID
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case state
        case keyID = "key_id"
        case teamID = "team_id"
    }
}
