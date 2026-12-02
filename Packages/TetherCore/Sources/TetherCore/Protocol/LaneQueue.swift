import Foundation

/// A connection's send queue: three FIFO lanes drained in strict order (control, input, bulk).
///
/// Bulk is chunked to 64 KiB before it is queued (see `DataChunker`), so a message on a higher
/// lane waits behind at most the one bulk frame already being written.
public struct LaneQueue: Sendable, Equatable {
    private var lanes: [Fifo] = Lane.allCases.map { _ in Fifo() }

    public init() {}

    public var count: Int { lanes.reduce(0) { $0 + $1.count } }

    public var isEmpty: Bool { count == 0 }

    public func count(in lane: Lane) -> Int { lanes[lane.rawValue].count }

    /// Queues a message on its type's lane.
    public mutating func enqueue(_ message: TSPMessage) {
        lanes[message.lane.rawValue].push(message)
    }

    /// The oldest message of the highest-priority non-empty lane.
    public mutating func dequeue() -> TSPMessage? {
        for index in lanes.indices where lanes[index].count > 0 {
            return lanes[index].pop()
        }
        return nil
    }

    /// Amortised O(1) FIFO.
    private struct Fifo: Sendable, Equatable {
        private var items: [TSPMessage] = []
        private var head = 0

        var count: Int { items.count - head }

        mutating func push(_ message: TSPMessage) {
            items.append(message)
        }

        mutating func pop() -> TSPMessage? {
            guard head < items.count else { return nil }
            let message = items[head]
            head += 1
            if head == items.count {
                items.removeAll(keepingCapacity: true)
                head = 0
            } else if head >= 64, head * 2 >= items.count {
                items.removeFirst(head)
                head = 0
            }
            return message
        }
    }
}
