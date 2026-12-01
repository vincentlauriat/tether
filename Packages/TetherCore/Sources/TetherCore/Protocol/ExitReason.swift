import Foundation

/// Why a session exited.
///
/// Open wire value: a string-backed struct, not a closed enum, so a value added by a newer peer
/// decodes instead of failing the frame (must-ignore).
public struct ExitReason: RawRepresentable, Sendable, Hashable, Codable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let processExited = ExitReason(rawValue: "process_exited")
    public static let killed = ExitReason(rawValue: "killed")
    public static let hostRestarted = ExitReason(rawValue: "host_restarted")
}
