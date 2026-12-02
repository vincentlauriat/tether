import Foundation

// Agent payloads: Event (0x0050), ApprovalRequest/Answer/Resolved (0x0060–0x0062),
// PushRegister and PairComplete (0x0070–0x0071).

/// `Event` (H→C): a normalized agent event or state change, numbered by the host-wide `ev_seq`.
public struct EventMessage: Sendable, Equatable, Codable {
    public var evSeq: UInt64
    public var eventID: WireID
    public var kind: EventKind
    /// Unix ms.
    public var at: Int64
    public var sessionID: WireID?
    public var agentKind: AgentKind?
    /// Free-form attributes; keys are not constrained by the codec.
    public var attrs: [String: JSONValue]?

    public init(evSeq: UInt64, eventID: WireID, kind: EventKind, at: Int64, sessionID: WireID? = nil,
                agentKind: AgentKind? = nil, attrs: [String: JSONValue]? = nil) {
        self.evSeq = evSeq
        self.eventID = eventID
        self.kind = kind
        self.at = at
        self.sessionID = sessionID
        self.agentKind = agentKind
        self.attrs = attrs
    }

    enum CodingKeys: String, CodingKey {
        case evSeq = "ev_seq"
        case eventID = "event_id"
        case kind, at
        case sessionID = "session_id"
        case agentKind = "agent_kind"
        case attrs
    }
}

/// `ApprovalRequest` (H→C): a pending approval with its real content.
public struct ApprovalRequest: Sendable, Equatable, Codable {
    public var requestID: WireID
    public var sessionID: WireID
    public var nonce: Base64URLBytes
    public var tool: String
    /// Agent-supplied text; clients render it inert.
    public var summary: String
    /// Unix ms.
    public var createdAt: Int64
    /// Unix ms.
    public var expiresAt: Int64
    public var toolInput: JSONValue?
    /// Host-supplied session name, shown beside the agent text.
    public var sessionName: String?
    /// Host-supplied working directory.
    public var cwd: String?
    /// Host-supplied agent kind of the session (`claude_code`), shown as the card's agent.
    public var agentKind: AgentKind?

    public init(requestID: WireID, sessionID: WireID, nonce: Base64URLBytes, tool: String, summary: String,
                createdAt: Int64, expiresAt: Int64, toolInput: JSONValue? = nil, sessionName: String? = nil,
                cwd: String? = nil, agentKind: AgentKind? = nil) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.nonce = nonce
        self.tool = tool
        self.summary = summary
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.toolInput = toolInput
        self.sessionName = sessionName
        self.cwd = cwd
        self.agentKind = agentKind
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case sessionID = "session_id"
        case nonce, tool, summary
        case createdAt = "created_at"
        case expiresAt = "expires_at"
        case toolInput = "tool_input"
        case sessionName = "session_name"
        case cwd
        case agentKind = "agent_kind"
    }
}

/// `ApprovalAnswer` (C→H): idempotent; the first valid answer wins.
public struct ApprovalAnswer: Sendable, Equatable, Codable {
    public var requestID: WireID
    public var nonce: Base64URLBytes
    public var decision: ApprovalDecision
    /// Optional text the user typed (for example a deny reason).
    public var message: String?
    /// The request's session, echoed from the `ApprovalRequest`; the host refuses an answer naming another session.
    public var sessionID: WireID?

    public init(requestID: WireID, nonce: Base64URLBytes, decision: ApprovalDecision, message: String? = nil,
                sessionID: WireID? = nil) {
        self.requestID = requestID
        self.nonce = nonce
        self.decision = decision
        self.message = message
        self.sessionID = sessionID
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case nonce, decision, message
        case sessionID = "session_id"
    }
}

/// `ApprovalResolved` (H→C, broadcast to every client).
public struct ApprovalResolved: Sendable, Equatable, Codable {
    public var requestID: WireID
    public var sessionID: WireID
    public var outcome: ApprovalOutcome
    /// Unix ms.
    public var at: Int64
    /// Device id that answered; a client that sees another device here shows "answered elsewhere".
    public var resolvedBy: String?
    /// Host-supplied name of the answering device ("Approved on {device}"): clients cannot list other devices.
    public var resolvedByName: String?

    public init(requestID: WireID, sessionID: WireID, outcome: ApprovalOutcome, at: Int64, resolvedBy: String? = nil,
                resolvedByName: String? = nil) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.outcome = outcome
        self.at = at
        self.resolvedBy = resolvedBy
        self.resolvedByName = resolvedByName
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case sessionID = "session_id"
        case outcome, at
        case resolvedBy = "resolved_by"
        case resolvedByName = "resolved_by_name"
    }
}

/// `PushRegister` (C→H): the device's APNs token.
public struct PushRegister: Sendable, Equatable, Codable {
    /// Hex APNs device token.
    public var token: String
    public var environment: PushEnvironment
    public var bundleID: String

    public init(token: String, environment: PushEnvironment, bundleID: String) {
        self.token = token
        self.environment = environment
        self.bundleID = bundleID
    }

    enum CodingKeys: String, CodingKey {
        case token, environment
        case bundleID = "bundle_id"
    }
}

/// `PairAccepted` (H→C, pairing-mode connections only): the proof verified and the device is paired. The host
/// closes the connection after it; the device reconnects as a paired device (`pairing-v1.md`).
public struct PairAccepted: Sendable, Equatable, Codable {
    public var hostID: String
    public var deviceID: String
    /// Unix ms.
    public var pairedAt: Int64

    public init(hostID: String, deviceID: String, pairedAt: Int64) {
        self.hostID = hostID
        self.deviceID = deviceID
        self.pairedAt = pairedAt
    }

    enum CodingKeys: String, CodingKey {
        case hostID = "host_id"
        case deviceID = "device_id"
        case pairedAt = "paired_at"
    }
}

/// `PairComplete` (C→H, pairing-mode connections only). The proof's construction is in `pairing-v1.md`.
public struct PairComplete: Sendable, Equatable, Codable {
    public var deviceName: String
    public var nonce: Base64URLBytes
    public var proof: Base64URLBytes

    public init(deviceName: String, nonce: Base64URLBytes, proof: Base64URLBytes) {
        self.deviceName = deviceName
        self.nonce = nonce
        self.proof = proof
    }

    enum CodingKeys: String, CodingKey {
        case deviceName = "device_name"
        case nonce, proof
    }
}
