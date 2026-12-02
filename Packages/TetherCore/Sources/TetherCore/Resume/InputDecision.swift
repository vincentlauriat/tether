import Foundation

/// What the host does with one `Input` chunk.
public enum InputDecision: Sendable, Equatable {
    /// Write these bytes (the part of the chunk not applied before) to the PTY.
    case apply(Data)
    /// Every byte was applied already (or the chunk is empty): drop it.
    case duplicate
    /// The chunk starts after the cursor, or its end would pass `UInt64.max`: drop it and
    /// re-announce `InputAck{in_next: expected}` so the client resends from there.
    case gap(expected: UInt64)
}
