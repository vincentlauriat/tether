import Foundation

/// Which agent (if any) runs in a session.
///
/// Open wire value: a string-backed struct, not a closed enum, so a value added by a newer peer
/// decodes instead of failing the frame (must-ignore).
public struct AgentKind: RawRepresentable, Sendable, Hashable, Codable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let shell = AgentKind(rawValue: "shell")
    public static let claudeCode = AgentKind(rawValue: "claude_code")
    public static let codex = AgentKind(rawValue: "codex")
}
