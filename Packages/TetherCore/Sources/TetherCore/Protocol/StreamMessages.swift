import Foundation

// Stream payloads: Attach, Detach, Ack (0x0020–0x0022), SnapshotBegin/End (0x0032, 0x0034),
// InputAck, Resize (0x0041–0x0042). The binary payload of Output, Replay, SnapshotChunk and
// Input is `DataFrame` (DataFrame.swift).

/// `Attach` (C→H): start streaming a session.
public struct Attach: Sendable, Equatable, Codable {
    public var sessionID: WireID
    /// Exclusive output offset: the first byte the client has not rendered.
    public var fromOutSeq: UInt64
    /// The lowest `in_seq` the client still holds unacknowledged.
    public var inNext: UInt64

    public init(sessionID: WireID, fromOutSeq: UInt64, inNext: UInt64) {
        self.sessionID = sessionID
        self.fromOutSeq = fromOutSeq
        self.inNext = inNext
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case fromOutSeq = "from_out_seq"
        case inNext = "in_next"
    }
}

/// `Detach` (C→H): stop streaming a session.
public struct Detach: Sendable, Equatable, Codable {
    public var sessionID: WireID

    public init(sessionID: WireID) {
        self.sessionID = sessionID
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
    }
}

/// `Ack` (C→H): output rendered so far.
public struct Ack: Sendable, Equatable, Codable {
    public var sessionID: WireID
    /// Exclusive offset: every byte below it has been rendered.
    public var outAck: UInt64

    public init(sessionID: WireID, outAck: UInt64) {
        self.sessionID = sessionID
        self.outAck = outAck
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case outAck = "out_ack"
    }
}

/// `SnapshotBegin` (H→C): the client resets its terminal; chunks follow, then `SnapshotEnd`.
public struct SnapshotBegin: Sendable, Equatable, Codable {
    public var sessionID: WireID
    /// The output offset the snapshot represents; `Replay` resumes from here.
    public var snapSeq: UInt64
    public var cols: UInt16
    public var rows: UInt16
    /// Total snapshot bytes, when known up front.
    public var totalBytes: UInt64?
    /// Line feeds (0x0A) in the session's output below `snapSeq`. A client that counted the line feeds it rendered
    /// tells how many lines of output it never received ("── {n} lines not available ──"). Optional, additive.
    public var lineFeeds: UInt64?

    public init(sessionID: WireID, snapSeq: UInt64, cols: UInt16, rows: UInt16, totalBytes: UInt64? = nil,
                lineFeeds: UInt64? = nil) {
        self.sessionID = sessionID
        self.snapSeq = snapSeq
        self.cols = cols
        self.rows = rows
        self.totalBytes = totalBytes
        self.lineFeeds = lineFeeds
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case snapSeq = "snap_seq"
        case cols, rows
        case totalBytes = "total_bytes"
        case lineFeeds = "line_feeds"
    }
}

/// `SnapshotEnd` (H→C).
public struct SnapshotEnd: Sendable, Equatable, Codable {
    public var sessionID: WireID
    public var snapSeq: UInt64

    public init(sessionID: WireID, snapSeq: UInt64) {
        self.sessionID = sessionID
        self.snapSeq = snapSeq
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case snapSeq = "snap_seq"
    }
}

/// `InputAck` (H→C): the host's input cursor.
public struct InputAck: Sendable, Equatable, Codable {
    public var sessionID: WireID
    /// The host's next expected `in_seq` (last applied + 1).
    public var inNext: UInt64

    public init(sessionID: WireID, inNext: UInt64) {
        self.sessionID = sessionID
        self.inNext = inNext
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case inNext = "in_next"
    }
}

/// `Resize` (C→H): applied only when the sender owns the size (AD-8).
public struct Resize: Sendable, Equatable, Codable {
    public var sessionID: WireID
    public var cols: UInt16
    public var rows: UInt16

    public init(sessionID: WireID, cols: UInt16, rows: UInt16) {
        self.sessionID = sessionID
        self.cols = cols
        self.rows = rows
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case cols, rows
    }
}
