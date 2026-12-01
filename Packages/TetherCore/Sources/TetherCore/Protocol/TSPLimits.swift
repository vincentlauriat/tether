import Foundation

/// Size limits of TSP v1 framing.
public enum TSPLimits: Sendable, Equatable {
    /// Largest `length` value (type + payload): 1 MiB.
    public static let maxFrameLength = 1_048_576
    /// Smallest `length` value: the type code alone.
    public static let minFrameLength = 2
    /// Largest byte count in one data frame: 64 KiB.
    public static let maxDataBytes = 65_536
    /// Frame header size: `length u32 | type u16`.
    public static let headerLength = 6
}
