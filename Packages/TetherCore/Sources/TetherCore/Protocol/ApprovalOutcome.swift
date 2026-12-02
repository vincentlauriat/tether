import Foundation

/// `ApprovalResolved.outcome`.
///
/// Open wire value: a string-backed struct, not a closed enum, so a value added by a newer peer
/// decodes instead of failing the frame (must-ignore).
public struct ApprovalOutcome: RawRepresentable, Sendable, Hashable, Codable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let approved = ApprovalOutcome(rawValue: "approved")
    public static let denied = ApprovalOutcome(rawValue: "denied")
    public static let expired = ApprovalOutcome(rawValue: "expired")
    public static let cancelled = ApprovalOutcome(rawValue: "cancelled")
}
