import Foundation

/// A normalized agent event (AD-12): what a per-agent adapter turns a vendor hook payload into.
///
/// Nothing above the adapter sees vendor JSON. `attrs` carries only non-secret, display-safe values; the kinds and
/// attribute keys are listed in `docs/contracts/agent-events-v1.md`. New kinds are additive (must-ignore).
public struct AgentEvent: Sendable, Equatable {
    /// UUIDv7.
    public var eventID: WireID
    /// The hosted Tether session, or `nil` for an agent the host observes but does not host.
    public var sessionID: WireID?
    public var agentKind: AgentKind
    public var kind: EventKind
    /// Unix ms.
    public var at: Int64
    public var attrs: [String: JSONValue]

    public init(eventID: WireID, sessionID: WireID?, agentKind: AgentKind, kind: EventKind, at: Int64,
                attrs: [String: JSONValue] = [:]) {
        self.eventID = eventID
        self.sessionID = sessionID
        self.agentKind = agentKind
        self.kind = kind
        self.at = at
        self.attrs = attrs
    }
}

extension EventMessage {
    /// The wire `Event` for `event`, numbered `evSeq`.
    public init(evSeq: UInt64, event: AgentEvent) {
        self.init(evSeq: evSeq, eventID: event.eventID, kind: event.kind, at: event.at, sessionID: event.sessionID,
                  agentKind: event.agentKind, attrs: event.attrs.isEmpty ? nil : event.attrs)
    }
}

/// The v1 event kinds (`docs/contracts/agent-events-v1.md` §2).
extension EventKind {
    /// The agent started, resumed, or was cleared (Claude Code `SessionStart`).
    public static let sessionStarted = EventKind(rawValue: "session_started")
    /// The user submitted a prompt; a turn begins (`UserPromptSubmit`).
    public static let promptSubmitted = EventKind(rawValue: "prompt_submitted")
    /// A tool finished, successfully or not (`PostToolUse`, `PostToolUseFailure`).
    public static let toolFinished = EventKind(rawValue: "tool_finished")
    /// The agent asks to use a tool (`PermissionRequest`, or the `permission_prompt` notification).
    public static let permissionRequested = EventKind(rawValue: "permission_requested")
    /// The agent waits for an answer that is not a permission (elicitation dialogs, `agent_needs_input`).
    public static let inputNeeded = EventKind(rawValue: "input_needed")
    /// The agent finished responding a while ago and the user has not typed since (`idle_prompt`).
    public static let idleReminder = EventKind(rawValue: "idle_reminder")
    /// Any other notification; no state change.
    public static let notification = EventKind(rawValue: "notification")
    /// The main agent finished responding (`Stop`).
    public static let turnFinished = EventKind(rawValue: "turn_finished")
    /// A subagent finished (`SubagentStop`); the main agent keeps going.
    public static let subagentFinished = EventKind(rawValue: "subagent_finished")
    /// The agent session ended (`SessionEnd`).
    public static let sessionEnded = EventKind(rawValue: "session_ended")
    /// A hook event the adapter does not map; recorded, no state change.
    public static let other = EventKind(rawValue: "other")
    /// The host raised an Approval for a permission request (E03 story 3); no state change.
    public static let approvalRaised = EventKind(rawValue: "approval_raised")
    /// An Approval was resolved: approved, denied, expired or cancelled, with who answered; no state change.
    public static let approvalResolved = EventKind(rawValue: "approval_resolved")
}
