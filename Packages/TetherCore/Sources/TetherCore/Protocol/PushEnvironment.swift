import Foundation

/// APNs environment of a push token.
///
/// Open wire value: a string-backed struct, not a closed enum, so a value added by a newer peer
/// decodes instead of failing the frame (must-ignore).
public struct PushEnvironment: RawRepresentable, Sendable, Hashable, Codable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let sandbox = PushEnvironment(rawValue: "sandbox")
    public static let production = PushEnvironment(rawValue: "production")
}
