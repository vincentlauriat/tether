import Foundation

/// The host-derived agent state shown by clients (AD-12).
///
/// Open wire value: a string-backed struct, not a closed enum, so a value added by a newer peer
/// decodes instead of failing the frame (must-ignore).
public struct AgentStateName: RawRepresentable, Sendable, Hashable, Codable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let unknown = AgentStateName(rawValue: "unknown")
    public static let working = AgentStateName(rawValue: "working")
    public static let waitingForInput = AgentStateName(rawValue: "waiting_for_input")
    public static let waitingForApproval = AgentStateName(rawValue: "waiting_for_approval")
    public static let idle = AgentStateName(rawValue: "idle")
    public static let done = AgentStateName(rawValue: "done")
}
