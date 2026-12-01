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
    /// Loopback port of the Claude Code hook listener (AD-10).
    public static let defaultHookPort: UInt16 = 7342
    /// Seconds without a hook event before a working session is marked hook-silent (UXQ-5).
    public static let defaultHookSilentSeconds: Double = 60

    /// Ring size per session as configured; use `effectiveRingBytes`.
    public var ringBytes: Int
    /// Journal cap per session in bytes.
    public var journalCapBytes: Int
    /// Days an exited session's folder is kept.
    public var retentionDays: Int
    /// TCP port of the remote TSP listener (AD-5).
    public var tspPort: UInt16
    /// Loopback port of the hook listener (AD-10).
    public var hookPort: UInt16
    /// Hook-silent threshold in seconds; use `hookSilentInterval`.
    public var hookSilentSeconds: Double
    /// Hold idle sleep off while an agent works or waits (AD-17).
    public var preventIdleSleep: Bool

    public init(ringBytes: Int = HostSettings.defaultRingBytes,
                journalCapBytes: Int = HostSettings.defaultJournalCapBytes,
                retentionDays: Int = HostSettings.defaultRetentionDays,
                tspPort: UInt16 = TetherConstants.tspPort,
                hookPort: UInt16 = HostSettings.defaultHookPort,
                hookSilentSeconds: Double = HostSettings.defaultHookSilentSeconds,
                preventIdleSleep: Bool = true) {
        self.ringBytes = ringBytes
        self.journalCapBytes = journalCapBytes
        self.retentionDays = retentionDays
        self.tspPort = tspPort
        self.hookPort = hookPort
        self.hookSilentSeconds = hookSilentSeconds
        self.preventIdleSleep = preventIdleSleep
    }

    /// The hook-silent threshold; a value that is not finite and positive gives the default.
    public var hookSilentInterval: Duration {
        let seconds = hookSilentSeconds.isFinite && hookSilentSeconds > 0 ? hookSilentSeconds : Self.defaultHookSilentSeconds
        return .milliseconds(Int64((seconds * 1000).rounded()))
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
        case hookPort = "hook_port"
        case hookSilentSeconds = "hook_silent_seconds"
        case preventIdleSleep = "prevent_idle_sleep"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ringBytes = try container.decodeIfPresent(Int.self, forKey: .ringBytes) ?? Self.defaultRingBytes
        journalCapBytes = try container.decodeIfPresent(Int.self, forKey: .journalCapBytes) ?? Self.defaultJournalCapBytes
        retentionDays = try container.decodeIfPresent(Int.self, forKey: .retentionDays) ?? Self.defaultRetentionDays
        tspPort = try container.decodeIfPresent(UInt16.self, forKey: .tspPort) ?? TetherConstants.tspPort
        hookPort = try container.decodeIfPresent(UInt16.self, forKey: .hookPort) ?? Self.defaultHookPort
        hookSilentSeconds = try container.decodeIfPresent(Double.self, forKey: .hookSilentSeconds)
            ?? Self.defaultHookSilentSeconds
        preventIdleSleep = try container.decodeIfPresent(Bool.self, forKey: .preventIdleSleep) ?? true
    }
}
