import Foundation

/// `Event.kind`. The list of kinds belongs to `docs/contracts/agent-events-v1.md` (E03); kinds are additive.
///
/// Open wire value: a string-backed struct, not a closed enum, so a value added by a newer peer
/// decodes instead of failing the frame (must-ignore).
public struct EventKind: RawRepresentable, Sendable, Hashable, Codable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}
