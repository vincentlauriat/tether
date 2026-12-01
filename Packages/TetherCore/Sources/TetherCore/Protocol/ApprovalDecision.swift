import Foundation

/// `ApprovalAnswer.decision`.
///
/// Open wire value: a string-backed struct, not a closed enum, so a value added by a newer peer
/// decodes instead of failing the frame (must-ignore).
public struct ApprovalDecision: RawRepresentable, Sendable, Hashable, Codable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let approve = ApprovalDecision(rawValue: "approve")
    public static let deny = ApprovalDecision(rawValue: "deny")
}
