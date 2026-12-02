import Foundation

/// `SessionInfo.state`.
///
/// Open wire value: a string-backed struct, not a closed enum, so a value added by a newer peer
/// decodes instead of failing the frame (must-ignore).
public struct SessionStateName: RawRepresentable, Sendable, Hashable, Codable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let running = SessionStateName(rawValue: "running")
    public static let exited = SessionStateName(rawValue: "exited")
}
