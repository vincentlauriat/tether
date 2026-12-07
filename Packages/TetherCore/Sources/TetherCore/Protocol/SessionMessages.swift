import Foundation

// Session payloads: SessionList, SessionUpdate, SessionCreate, SessionCreated, SessionKill, SessionRemove,
// SessionRestart
// (codes 0x0010–0x0014), plus the SessionInfo record they share.

/// One session as the host describes it.
public struct SessionInfo: Sendable, Equatable, Codable {
    public var sessionID: WireID
    public var state: SessionStateName
    public var cols: UInt16
    public var rows: UInt16
    /// The host's current output head (exclusive end of the bytes produced so far).
    public var outSeq: UInt64
    /// Unix ms.
    public var createdAt: Int64
    public var name: String?
    public var cwd: String?
    public var agentKind: AgentKind?
    public var agentState: AgentStateName?
    /// Device id of the size owner (AD-8).
    public var sizeOwner: String?
    public var exitReason: ExitReason?
    public var exitCode: Int32?
    /// True while the agent is `working`, its PTY is alive and no hook event arrived for the host's threshold
    /// (E03 story 1); omitted otherwise.
    public var hookSilent: Bool?

    public init(sessionID: WireID, state: SessionStateName, cols: UInt16, rows: UInt16, outSeq: UInt64,
                createdAt: Int64, name: String? = nil, cwd: String? = nil, agentKind: AgentKind? = nil,
                agentState: AgentStateName? = nil, sizeOwner: String? = nil, exitReason: ExitReason? = nil,
                exitCode: Int32? = nil, hookSilent: Bool? = nil) {
        self.sessionID = sessionID
        self.state = state
        self.cols = cols
        self.rows = rows
        self.outSeq = outSeq
        self.createdAt = createdAt
        self.name = name
        self.cwd = cwd
        self.agentKind = agentKind
        self.agentState = agentState
        self.sizeOwner = sizeOwner
        self.exitReason = exitReason
        self.exitCode = exitCode
        self.hookSilent = hookSilent
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case state, cols, rows
        case outSeq = "out_seq"
        case createdAt = "created_at"
        case name, cwd
        case agentKind = "agent_kind"
        case agentState = "agent_state"
        case sizeOwner = "size_owner"
        case exitReason = "exit_reason"
        case exitCode = "exit_code"
        case hookSilent = "hook_silent"
    }
}

/// `SessionList` (H→C): the full list.
public struct SessionList: Sendable, Equatable, Codable {
    public var sessions: [SessionInfo]

    public init(sessions: [SessionInfo]) {
        self.sessions = sessions
    }

    enum CodingKeys: String, CodingKey {
        case sessions
    }
}

/// `SessionUpdate` (H→C): a delta; only the fields present changed.
public struct SessionUpdate: Sendable, Equatable, Codable {
    public var sessionID: WireID
    public var state: SessionStateName?
    public var name: String?
    public var cwd: String?
    public var agentKind: AgentKind?
    public var agentState: AgentStateName?
    public var cols: UInt16?
    public var rows: UInt16?
    public var sizeOwner: String?
    public var exitReason: ExitReason?
    public var exitCode: Int32?
    /// True when the session left the host's list (pruned).
    public var removed: Bool?
    /// The hook-silent mark changed (see `SessionInfo.hookSilent`).
    public var hookSilent: Bool?

    public init(sessionID: WireID, state: SessionStateName? = nil, name: String? = nil, cwd: String? = nil,
                agentKind: AgentKind? = nil, agentState: AgentStateName? = nil, cols: UInt16? = nil,
                rows: UInt16? = nil, sizeOwner: String? = nil, exitReason: ExitReason? = nil,
                exitCode: Int32? = nil, removed: Bool? = nil, hookSilent: Bool? = nil) {
        self.sessionID = sessionID
        self.state = state
        self.name = name
        self.cwd = cwd
        self.agentKind = agentKind
        self.agentState = agentState
        self.cols = cols
        self.rows = rows
        self.sizeOwner = sizeOwner
        self.exitReason = exitReason
        self.exitCode = exitCode
        self.removed = removed
        self.hookSilent = hookSilent
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case state, name, cwd
        case agentKind = "agent_kind"
        case agentState = "agent_state"
        case cols, rows
        case sizeOwner = "size_owner"
        case exitReason = "exit_reason"
        case exitCode = "exit_code"
        case removed
        case hookSilent = "hook_silent"
    }
}

/// `SessionCreate` (C→H, local client only in v1): launch `argv` through the login shell.
public struct SessionCreate: Sendable, Equatable, Codable {
    public var requestID: WireID
    public var argv: [String]
    public var cols: UInt16
    public var rows: UInt16
    public var cwd: String?
    public var agentKind: AgentKind?
    public var name: String?

    public init(requestID: WireID, argv: [String], cols: UInt16, rows: UInt16, cwd: String? = nil,
                agentKind: AgentKind? = nil, name: String? = nil) {
        self.requestID = requestID
        self.argv = argv
        self.cols = cols
        self.rows = rows
        self.cwd = cwd
        self.agentKind = agentKind
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case argv, cols, rows, cwd
        case agentKind = "agent_kind"
        case name
    }
}

/// `SessionCreated` (H→C): answer to `SessionCreate`.
public struct SessionCreated: Sendable, Equatable, Codable {
    public var requestID: WireID
    public var session: SessionInfo

    public init(requestID: WireID, session: SessionInfo) {
        self.requestID = requestID
        self.session = session
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case session
    }
}

/// `SessionKill` (C→H): SIGHUP, then SIGKILL after 5 s.
public struct SessionKill: Sendable, Equatable, Codable {
    public var sessionID: WireID

    public init(sessionID: WireID) {
        self.sessionID = sessionID
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
    }
}

/// `SessionRemove` (C→H): deletes the session from the host, ending it first if it still runs. Every client then
/// gets `SessionUpdate{removed: true}`. Sent only to hosts that list `HostFeature.sessionRemove`.
public struct SessionRemove: Sendable, Equatable, Codable {
    public var sessionID: WireID

    public init(sessionID: WireID) {
        self.sessionID = sessionID
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
    }
}

/// `SessionRestart` (C→H): runs the session's command again, in its directory and under its name, ending it first
/// if it still runs. The host answers `SessionCreated{request_id}` with the new session and removes the old one.
/// Sent only to hosts that list `HostFeature.sessionRestart`.
public struct SessionRestart: Sendable, Equatable, Codable {
    public var requestID: WireID
    public var sessionID: WireID
    public var cols: UInt16
    public var rows: UInt16

    public init(requestID: WireID, sessionID: WireID, cols: UInt16, rows: UInt16) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.cols = cols
        self.rows = rows
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case sessionID = "session_id"
        case cols
        case rows
    }
}
