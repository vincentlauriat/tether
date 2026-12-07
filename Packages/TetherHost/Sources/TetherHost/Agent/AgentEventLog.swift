#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
#if canImport(os)
import os
#endif
import TetherCore

/// The host-wide agent event log (AD-7, AD-13, `docs/contracts/agent-events-v1.md` §5): assigns `ev_seq`, keeps the
/// last `ringCapacity` events in memory, appends each to `events.jsonl` (rotated before it passes `rotateBytes`) and
/// hands it to the one live consumer (the TSP server).
public actor AgentEventLog {
    public static let defaultRingCapacity = 10_000
    public static let defaultRotateBytes = 16 * 1024 * 1024

    /// What a connecting client gets for its `Hello.ev_ack`.
    public struct Replay: Sendable, Equatable {
        /// `Welcome.ev_seq`: the next number the log will assign.
        public var next: UInt64
        /// Events from `ev_ack` up to `next`; `nil` when `ev_ack` is outside the ring (send a fresh `SessionList`).
        public var events: [EventMessage]?
    }

    /// Every appended event, in `ev_seq` order (one consumer). Finishes after `close()`.
    public nonisolated let events: AsyncStream<EventMessage>
    private nonisolated let continuation: AsyncStream<EventMessage>.Continuation

    public nonisolated let url: URL
    public nonisolated let rotatedURL: URL
    private let ringCapacity: Int
    private let rotateBytes: Int
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "events")

    private var ring: [EventMessage] = []
    /// Index of the oldest event in `ring` once it is full.
    private var ringStart = 0
    private(set) var nextSeq: UInt64
    private var fileSize: Int

    public init(storage: HostStorage, ringCapacity: Int = AgentEventLog.defaultRingCapacity,
                rotateBytes: Int = AgentEventLog.defaultRotateBytes) {
        url = storage.eventsURL
        rotatedURL = storage.rotatedEventsURL
        self.ringCapacity = max(ringCapacity, 1)
        self.rotateBytes = max(rotateBytes, 1)
        (events, continuation) = AsyncStream.makeStream(of: EventMessage.self, bufferingPolicy: .bufferingNewest(4096))
        let size = (try? FileManager.default.attributesOfItem(atPath: storage.eventsURL.path(percentEncoded: false))[.size]
            as? Int) ?? 0
        fileSize = size
        let last = Self.lastSeq(in: storage.eventsURL) ?? Self.lastSeq(in: storage.rotatedEventsURL)
        nextSeq = last.map { $0 &+ 1 } ?? 0
    }

    /// Numbers `event`, keeps it, logs it and hands it to the live consumer; returns the wire `Event`.
    @discardableResult
    public func append(_ event: AgentEvent) -> EventMessage {
        let message = EventMessage(evSeq: nextSeq, event: event)
        nextSeq &+= 1
        if ring.count < ringCapacity {
            ring.append(message)
        } else {
            ring[ringStart] = message
            ringStart = (ringStart + 1) % ringCapacity
        }
        write(message)
        continuation.yield(message)
        return message
    }

    /// The replay for `evAck` (exclusive cursor), taken in one actor turn with the head.
    public func replay(from evAck: UInt64?) -> Replay {
        guard let evAck else { return Replay(next: nextSeq, events: []) }
        let oldest = ring.isEmpty ? nextSeq : ring[ringStart].evSeq
        guard evAck >= oldest, evAck <= nextSeq else { return Replay(next: nextSeq, events: nil) }
        let ordered = Array(ring[ringStart...] + ring[..<ringStart])
        return Replay(next: nextSeq, events: ordered.filter { $0.evSeq >= evAck })
    }

    /// Ends the live stream.
    public func close() {
        continuation.finish()
    }

    private func write(_ message: EventMessage) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? encoder.encode(message) else { return }
        line.append(0x0A)
        if fileSize > 0, fileSize + line.count > rotateBytes {
            let path = url.path(percentEncoded: false)
            if rename(path, rotatedURL.path(percentEncoded: false)) == 0 {
                fileSize = 0
            } else {
                logger.error("events.jsonl: rotation failed, errno \(errno, privacy: .public)")
            }
        }
        // 0600 explicitly, never through the umask; one write per line with O_APPEND.
        let fd = open(url.path(percentEncoded: false), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            logger.error("events.jsonl: open failed, errno \(errno, privacy: .public)")
            return
        }
        defer { Foundation.close(fd) }
        let written = line.withUnsafeBytes { Foundation.write(fd, $0.baseAddress, $0.count) }
        if written == line.count {
            fileSize += line.count
        } else {
            logger.error("events.jsonl: short write")
        }
    }

    /// `ev_seq` of the last complete line of `url`, reading at most its last 64 KiB.
    static func lastSeq(in url: URL) -> UInt64? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end > 0 else { return nil }
        let start = end > 65_536 ? end - 65_536 : 0
        try? handle.seek(toOffset: start)
        guard let tail = try? handle.readToEnd() else { return nil }
        for line in tail.split(separator: 0x0A).reversed() {
            if let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
               let seq = (object["ev_seq"] as? NSNumber)?.uint64Value {
                return seq
            }
        }
        return nil
    }
}
