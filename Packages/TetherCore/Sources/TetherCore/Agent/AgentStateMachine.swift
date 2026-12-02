import Foundation

/// Folds a session's agent events and PTY liveness into one `AgentState` (AD-12).
///
/// The table is `docs/contracts/agent-events-v1.md` §3. The fold depends only on the event kind and on whether the
/// PTY has exited: the same kind gives the same next state from every state, and an unknown kind changes nothing.
/// Once the PTY has exited the state is `done` for good.
public struct AgentStateMachine: Sendable, Equatable {
    public private(set) var state: AgentStateName
    public private(set) var processExited = false

    public init(state: AgentStateName = .unknown) {
        self.state = state
    }

    /// The state `kind` leads to, or `nil` when it leaves the state unchanged.
    public static func target(of kind: EventKind) -> AgentStateName? {
        switch kind {
        case .sessionStarted, .idleReminder, .turnFinished: .idle
        case .promptSubmitted, .toolFinished: .working
        case .permissionRequested: .waitingForApproval
        case .inputNeeded: .waitingForInput
        case .sessionEnded: .done
        default: nil
        }
    }

    /// Applies one event; returns the new state when it changed.
    @discardableResult
    public mutating func apply(_ kind: EventKind) -> AgentStateName? {
        guard !processExited, let next = Self.target(of: kind), next != state else { return nil }
        state = next
        return next
    }

    /// An Approval of this session was approved or denied on a device and none is left pending: the agent goes on
    /// (the tool runs, or Claude Code reads the denial), so `waiting_for_approval` becomes `working`. Any other state
    /// is unchanged. Returns `.working` when the state changed (`docs/contracts/agent-events-v1.md` §3).
    @discardableResult
    public mutating func approvalAnswered() -> AgentStateName? {
        guard !processExited, state == .waitingForApproval else { return nil }
        state = .working
        return .working
    }

    /// The session's PTY child exited; returns `.done` when the state changed.
    @discardableResult
    public mutating func ptyExited() -> AgentStateName? {
        processExited = true
        guard state != .done else { return nil }
        state = .done
        return .done
    }
}
