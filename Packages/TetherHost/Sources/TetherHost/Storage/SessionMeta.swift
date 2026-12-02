import Foundation
import TetherCore

/// `sessions/<session_id>/meta.json` (`docs/contracts/host-storage.md`).
public struct SessionMeta: Sendable, Equatable, Codable {
    /// Host-side lifecycle as written to disk. `starting` never reaches the wire.
    public enum State: String, Sendable, Codable {
        case starting, running, exited
    }

    public var sessionID: WireID
    public var argv: [String]
    public var cwd: String?
    public var createdAt: Date
    public var endedAt: Date?
    public var state: State
    public var exitReason: ExitReason?
    public var exitCode: Int32?
    /// `out_seq` of the first byte of `scrollback.log`.
    public var journalStartSeq: UInt64
    /// Output head when the meta was last written (exact once `exited`).
    public var outSeq: UInt64
    public var cols: UInt16
    public var rows: UInt16

    public init(sessionID: WireID, argv: [String], cwd: String?, createdAt: Date, endedAt: Date? = nil,
                state: State, exitReason: ExitReason? = nil, exitCode: Int32? = nil, journalStartSeq: UInt64 = 0,
                outSeq: UInt64 = 0, cols: UInt16, rows: UInt16) {
        self.sessionID = sessionID
        self.argv = argv
        self.cwd = cwd
        self.createdAt = createdAt
        self.endedAt = endedAt
        self.state = state
        self.exitReason = exitReason
        self.exitCode = exitCode
        self.journalStartSeq = journalStartSeq
        self.outSeq = outSeq
        self.cols = cols
        self.rows = rows
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case argv, cwd
        case createdAt = "created_at"
        case endedAt = "ended_at"
        case state
        case exitReason = "exit_reason"
        case exitCode = "exit_code"
        case journalStartSeq = "journal_start_seq"
        case outSeq = "out_seq"
        case cols, rows
    }

    /// The outward listing shape. `starting` maps to `running` on the wire.
    public var info: SessionInfo {
        SessionInfo(sessionID: sessionID, state: state == .exited ? .exited : .running, cols: cols, rows: rows,
                    outSeq: outSeq, createdAt: Self.unixMillis(createdAt), cwd: cwd,
                    exitReason: exitReason, exitCode: exitCode)
    }

    static func unixMillis(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    // MARK: - File coding (`HostJSON`)

    static func encoded(_ meta: SessionMeta) throws -> Data {
        try HostJSON.encoder().encode(meta)
    }

    static func decoded(_ data: Data) throws -> SessionMeta {
        try HostJSON.decoder().decode(SessionMeta.self, from: data)
    }
}
