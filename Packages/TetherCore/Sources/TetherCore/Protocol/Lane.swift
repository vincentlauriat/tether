import Foundation

/// Send-queue lanes, drained in strict order: control before input before bulk (AD-6).
public enum Lane: Int, Sendable, Equatable, Hashable, CaseIterable, Comparable {
    case control = 0
    case input = 1
    case bulk = 2

    public static func < (lhs: Lane, rhs: Lane) -> Bool { lhs.rawValue < rhs.rawValue }
}
