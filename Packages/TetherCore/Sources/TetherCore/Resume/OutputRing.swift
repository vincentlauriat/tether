import Foundation

/// What the host sends for `Attach{from_out_seq: F}`.
public enum ReplayDecision: Sendable, Equatable {
    /// The ring still holds every byte from `from` to the head: replay them (possibly zero bytes).
    case replay(from: UInt64)
    /// `from` is older than the ring, or ahead of the head: repaint from a snapshot.
    case snapshot

    /// The window rule: replay when `oldest ≤ from ≤ head`, otherwise snapshot.
    public static func decide(oldest: UInt64, head: UInt64, from: UInt64) -> ReplayDecision {
        oldest <= from && from <= head ? .replay(from: from) : .snapshot
    }

    /// The window rule for a ring of `capacity` bytes that started at offset 0 and has reached `head`:
    /// `oldest = max(0, head − capacity)`, computed without underflow.
    public static func decide(capacity: UInt64, head: UInt64, from: UInt64) -> ReplayDecision {
        decide(oldest: head >= capacity ? head - capacity : 0, head: head, from: from)
    }
}

/// The last `capacity` bytes of a session's PTY output, numbered by the u64 offset `out_seq` (AD-7).
public struct OutputRing: Sendable, Equatable {
    /// Maximum bytes held.
    public let capacity: Int
    /// Exclusive end of everything appended: the next byte's offset.
    public private(set) var headSeq: UInt64

    private var storage: [UInt8] = []
    /// Index in `storage` of the oldest byte once `storage` is full; 0 before.
    private var start = 0

    /// - Parameters:
    ///   - capacity: bytes to keep; must be positive.
    ///   - startSeq: offset of the first byte this ring will receive.
    public init(capacity: Int, startSeq: UInt64 = 0) {
        precondition(capacity > 0, "OutputRing capacity must be positive")
        self.capacity = capacity
        headSeq = startSeq
    }

    /// Bytes currently held.
    public var count: Int { storage.count }

    /// Offset of the oldest byte held (equals `headSeq` when the ring is empty).
    public var oldestSeq: UInt64 { headSeq - UInt64(storage.count) }

    /// Appends output; when more than `capacity` bytes are held, the oldest are dropped.
    ///
    /// Throws `sequenceOverflow` (and changes nothing) if `headSeq` would pass `UInt64.max`.
    public mutating func append(_ data: Data) throws(TetherError) {
        guard !data.isEmpty else { return }
        let (newHead, overflow) = headSeq.addingReportingOverflow(UInt64(data.count))
        guard !overflow else { throw .sequenceOverflow }
        headSeq = newHead

        var rest = ArraySlice(data.count > capacity ? Array(data.suffix(capacity)) : Array(data))
        if storage.count < capacity {
            let take = min(capacity - storage.count, rest.count)
            storage.append(contentsOf: rest.prefix(take))
            rest = rest.dropFirst(take)
        }
        // Full ring: `start` is both the oldest byte and the next write position.
        while !rest.isEmpty {
            let run = min(capacity - start, rest.count)
            storage.replaceSubrange(start..<(start + run), with: rest.prefix(run))
            start = (start + run) % capacity
            rest = rest.dropFirst(run)
        }
    }

    /// The decision for an attach from offset `from`.
    public func decision(from: UInt64) -> ReplayDecision {
        ReplayDecision.decide(oldest: oldestSeq, head: headSeq, from: from)
    }

    /// The bytes from `from` to the head, or `nil` when `from` is outside the window.
    public func bytes(from: UInt64) -> Data? {
        guard case .replay = decision(from: from) else { return nil }
        let skip = Int(from - oldestSeq)
        let n = storage.count - skip
        var out = Data(capacity: n)
        let first = (start + skip) % max(storage.count, 1)
        let firstRun = min(n, storage.count - first)
        out.append(contentsOf: storage[first..<(first + firstRun)])
        out.append(contentsOf: storage[0..<(n - firstRun)])
        return out
    }
}
