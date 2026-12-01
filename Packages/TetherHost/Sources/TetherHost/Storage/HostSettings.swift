import Foundation
import TetherCore

/// The session-related keys of `host.json` (AD-13, `docs/contracts/host-storage.md`).
///
/// Missing keys take their defaults and unknown keys are ignored, so later stories can add keys to the same file.
/// This story only reads the file; story 1.6 writes it.
public struct HostSettings: Sendable, Equatable, Codable {
    public static let mebibyte = 1024 * 1024
    public static let defaultRingBytes = 8 * mebibyte
    public static let ringBytesRange = (1 * mebibyte)...(64 * mebibyte)
    public static let defaultJournalCapBytes = 64 * mebibyte
    public static let defaultRetentionDays = 7

    /// Ring size per session as configured; use `effectiveRingBytes`.
    public var ringBytes: Int
    /// Journal cap per session in bytes.
    public var journalCapBytes: Int
    /// Days an exited session's folder is kept.
    public var retentionDays: Int
    /// TCP port of the remote TSP listener (AD-5).
    public var tspPort: UInt16

    public init(ringBytes: Int = HostSettings.defaultRingBytes,
                journalCapBytes: Int = HostSettings.defaultJournalCapBytes,
                retentionDays: Int = HostSettings.defaultRetentionDays,
                tspPort: UInt16 = TetherConstants.tspPort) {
        self.ringBytes = ringBytes
        self.journalCapBytes = journalCapBytes
        self.retentionDays = retentionDays
        self.tspPort = tspPort
    }

    /// `ringBytes` clamped to 1…64 MiB (AD-7).
    public var effectiveRingBytes: Int {
        min(max(ringBytes, Self.ringBytesRange.lowerBound), Self.ringBytesRange.upperBound)
    }

    /// `journalCapBytes`, at least one byte.
    public var effectiveJournalCapBytes: Int {
        max(journalCapBytes, 1)
    }

    /// `retentionDays` as seconds, never negative.
    public var retentionInterval: TimeInterval {
        TimeInterval(max(retentionDays, 0)) * 86_400
    }

    enum CodingKeys: String, CodingKey {
        case ringBytes = "ring_bytes"
        case journalCapBytes = "journal_cap_bytes"
        case retentionDays = "retention_days"
        case tspPort = "tsp_port"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ringBytes = try container.decodeIfPresent(Int.self, forKey: .ringBytes) ?? Self.defaultRingBytes
        journalCapBytes = try container.decodeIfPresent(Int.self, forKey: .journalCapBytes) ?? Self.defaultJournalCapBytes
        retentionDays = try container.decodeIfPresent(Int.self, forKey: .retentionDays) ?? Self.defaultRetentionDays
        tspPort = try container.decodeIfPresent(UInt16.self, forKey: .tspPort) ?? TetherConstants.tspPort
    }
}
