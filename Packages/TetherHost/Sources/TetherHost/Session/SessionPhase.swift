import Foundation
import TetherCore

/// A session's host-side lifecycle: `starting` → `running` → `exited`.
///
/// `starting` (spawned, no output read yet) is host-internal: on the wire it reads as `running`.
public enum SessionPhase: Sendable, Equatable {
    case starting
    case running
    case exited(reason: ExitReason, code: Int32?)

    /// `SessionInfo.state`.
    public var wireState: SessionStateName {
        if case .exited = self { return .exited }
        return .running
    }

    var metaState: SessionMeta.State {
        switch self {
        case .starting: .starting
        case .running: .running
        case .exited: .exited
        }
    }
}

/// A run of PTY output and the `out_seq` of its first byte.
public struct OutputChunk: Sendable, Equatable {
    public var seq: UInt64
    public var bytes: Data

    public init(seq: UInt64, bytes: Data) {
        self.seq = seq
        self.bytes = bytes
    }

    /// Exclusive end offset.
    public var endSeq: UInt64 { seq + UInt64(bytes.count) }
}

/// A VT repaint of a session's screen at output offset `snapSeq` (AD-7 snapshot fallback).
public struct ScreenSnapshot: Sendable, Equatable {
    public var snapSeq: UInt64
    public var cols: UInt16
    public var rows: UInt16
    public var repaint: Data
    /// Line feeds in the output below `snapSeq` (`SnapshotBegin.line_feeds`).
    public var lineFeeds: UInt64? = nil
}

/// How an attachment from `from_out_seq` starts (TSP §8), decided in one session turn.
public enum AttachStart: Sendable, Equatable {
    /// The ring holds `from..<head`: replay those bytes (possibly none), then live output from `head`.
    case replay(from: UInt64, head: UInt64)
    /// `from` left the ring or is ahead of the head: repaint, then live output from `snapSeq`.
    case snapshot(ScreenSnapshot)

    /// Offset of the first live `Output` byte.
    public var liveFrom: UInt64 {
        switch self {
        case .replay(_, let head): head
        case .snapshot(let snapshot): snapshot.snapSeq
        }
    }
}
