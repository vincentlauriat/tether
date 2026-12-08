import Foundation

// Connection payloads: Hello, Welcome, Error, Ping, Pong (codes 0x0001–0x0005).
// Grouped in one file because each is a handful of fields (see the plan's design notes).

/// Per-session resume cursor sent in `Hello`.
public struct ResumeCursor: Sendable, Equatable, Codable {
    public var sessionID: WireID
    /// Exclusive output offset: the first byte the client has not rendered yet.
    public var outAck: UInt64
    /// The lowest `in_seq` the client still holds unacknowledged.
    public var inNext: UInt64

    public init(sessionID: WireID, outAck: UInt64, inNext: UInt64) {
        self.sessionID = sessionID
        self.outAck = outAck
        self.inNext = inNext
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case outAck = "out_ack"
        case inNext = "in_next"
    }
}

/// `Hello` (C→H, first frame of every connection).
public struct Hello: Sendable, Equatable, Codable {
    public var protoMin: UInt16
    public var protoMax: UInt16
    /// Base32 SPKI-hash device id (AD-9), not a UUID.
    public var deviceID: String
    public var appVersion: String
    public var resume: [ResumeCursor]
    /// Exclusive event cursor; omitted on a first connection.
    public var evAck: UInt64?

    public init(protoMin: UInt16, protoMax: UInt16, deviceID: String, appVersion: String,
                resume: [ResumeCursor] = [], evAck: UInt64? = nil) {
        self.protoMin = protoMin
        self.protoMax = protoMax
        self.deviceID = deviceID
        self.appVersion = appVersion
        self.resume = resume
        self.evAck = evAck
    }

    enum CodingKeys: String, CodingKey {
        case protoMin = "proto_min"
        case protoMax = "proto_max"
        case deviceID = "device_id"
        case appVersion = "app_version"
        case resume
        case evAck = "ev_ack"
    }
}

/// `Welcome` (H→C, answer to `Hello`).
public struct Welcome: Sendable, Equatable, Codable {
    public var proto: UInt16
    /// Base32 SPKI-hash host id (AD-9).
    public var hostID: String
    public var hostVersion: String
    public var sessions: [SessionInfo]
    /// The host's next event sequence number.
    public var evSeq: UInt64
    /// The host's display name (the Mac's computer name), optional: clients show "Mac" without it.
    public var hostName: String?
    /// The host's current addresses (remote connections only), in dialling order: devices refresh the addresses
    /// they stored at pairing from it. Older hosts omit it.
    public var hostAddresses: [String]?
    /// What this host can do beyond TSP v1's base (`HostFeature`). A host skips message types it does not know, so a
    /// client sends an optional request only when its feature is listed. Older hosts omit it.
    public var features: [String]?

    public init(proto: UInt16, hostID: String, hostVersion: String, sessions: [SessionInfo], evSeq: UInt64,
                hostName: String? = nil, hostAddresses: [String]? = nil, features: [String]? = nil) {
        self.proto = proto
        self.hostID = hostID
        self.hostVersion = hostVersion
        self.sessions = sessions
        self.evSeq = evSeq
        self.hostName = hostName
        self.hostAddresses = hostAddresses
        self.features = features
    }

    /// Whether this host listed `feature`.
    public func supports(_ feature: String) -> Bool {
        features?.contains(feature) ?? false
    }

    enum CodingKeys: String, CodingKey {
        case proto
        case hostID = "host_id"
        case hostVersion = "host_version"
        case sessions
        case evSeq = "ev_seq"
        case hostName = "host_name"
        case hostAddresses = "host_addrs"
        case features
    }
}

/// Feature names a host lists in `Welcome.features`.
public enum HostFeature {
    /// The host accepts `SessionRemove`.
    public static let sessionRemove = "session.remove"
    /// The host accepts `SessionRestart`.
    public static let sessionRestart = "session.restart"
    /// A paired device may send `SessionCreate`, and a launch that fails is answered `session.launch_failed`
    /// (non-fatal) instead of closing the connection.
    public static let sessionCreate = "session.create"
    /// The host answers `FolderList` (folder picker for a new session).
    public static let folderList = "folder.list"
}

/// `Error` (both directions): the typed error envelope.
public struct ProtocolError: Sendable, Equatable, Codable {
    /// Dotted code (`TetherError.wireCode`); unknown codes must be accepted.
    public var code: String
    public var message: String
    /// When true the sender closes the connection after this frame.
    public var fatal: Bool
    /// The id the error refers to (`request_id`, `session_id`), if any.
    public var ref: String?

    public init(code: String, message: String, fatal: Bool, ref: String? = nil) {
        self.code = code
        self.message = message
        self.fatal = fatal
        self.ref = ref
    }

    public init(_ error: TetherError, message: String, ref: String? = nil) {
        self.init(code: error.wireCode, message: message, fatal: error.isFatal, ref: ref)
    }

    /// The known error for `code`, or `nil` for a code from a newer peer.
    public var knownError: TetherError? { TetherError(wireCode: code) }

    enum CodingKeys: String, CodingKey {
        case code, message, fatal, ref
    }
}

/// `Ping` (both directions): liveness probe.
public struct Ping: Sendable, Equatable, Codable {
    public var id: UInt64
    /// Unix ms at send time.
    public var sentAt: Int64

    public init(id: UInt64, sentAt: Int64) {
        self.id = id
        self.sentAt = sentAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case sentAt = "sent_at"
    }
}

/// `Pong` (both directions): echoes the `Ping` fields so the sender measures RTT.
public struct Pong: Sendable, Equatable, Codable {
    public var id: UInt64
    public var sentAt: Int64

    public init(id: UInt64, sentAt: Int64) {
        self.id = id
        self.sentAt = sentAt
    }

    public init(echoing ping: Ping) {
        self.init(id: ping.id, sentAt: ping.sentAt)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case sentAt = "sent_at"
    }
}
