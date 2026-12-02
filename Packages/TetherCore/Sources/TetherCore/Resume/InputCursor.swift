import Foundation

/// The host's per (device, session) input dedupe cursor (AD-7).
///
/// `nextInSeq` is `last_applied + 1`: the offset of the next byte the host expects. How a client's
/// `Attach`/`Hello` `in_next` seeds a new cursor is in `docs/protocol/tsp-v1.md` §8 (Input).
public struct InputCursor: Sendable, Equatable {
    public private(set) var nextInSeq: UInt64

    public init(nextInSeq: UInt64 = 0) {
        self.nextInSeq = nextInSeq
    }

    /// Applies only the bytes at or after the cursor, each exactly once.
    public mutating func accept(seq: UInt64, bytes: Data) -> InputDecision {
        guard !bytes.isEmpty else { return .duplicate }
        guard seq <= nextInSeq else { return .gap(expected: nextInSeq) }
        let (end, overflow) = seq.addingReportingOverflow(UInt64(bytes.count))
        guard !overflow else { return .gap(expected: nextInSeq) }
        guard end > nextInSeq else { return .duplicate }
        let skip = Int(nextInSeq - seq)
        nextInSeq = end
        return .apply(Data(bytes.dropFirst(skip)))
    }
}
