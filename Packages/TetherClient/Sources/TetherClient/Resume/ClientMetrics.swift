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

/// Client-side resume instrumentation (OKR-2, spine telemetry hooks): an `os_signpost` interval from `resume.start`
/// (the app back in the foreground, the network back, or a link lost while visible) to `first.frame` (the open
/// terminal's first frame after the resume), and one line per resume in a local `metrics.jsonl`. Nothing is
/// uploaded (INV-2); `Scripts/resume-report.sh` reads an exported file.
public final class ClientMetrics: Sendable {
    /// One resume in flight.
    public struct Interval: Sendable {
        let state: OSSignpostIntervalState
        let started: ContinuousClock.Instant
        let startedAt: Date
        public let trigger: Trigger
    }

    /// What started the resume.
    public enum Trigger: String, Sendable {
        case foreground
        case network
        case linkLost = "link_lost"
        case launch
    }

    /// How the first frame repainted the terminal.
    public enum Path: String, Sendable {
        case replay
        case snapshot
    }

    public let url: URL
    private let signposter = OSSignposter(subsystem: TetherConstants.logSubsystem, category: "resume")
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "metrics")

    public init(url: URL) {
        self.url = url
    }

    /// The app's file: `Documents/metrics.jsonl` (exported through the Xcode container download or Files).
    public static func defaultURL() -> URL {
        URL.documentsDirectory.appending(path: "metrics.jsonl")
    }

    /// `resume.start`.
    public func begin(_ trigger: Trigger) -> Interval {
        let id = signposter.makeSignpostID()
        let state = signposter.beginInterval("resume", id: id, "resume.start \(trigger.rawValue, privacy: .public)")
        return Interval(state: state, started: .now, startedAt: Date(), trigger: trigger)
    }

    /// The resume ended without a terminal to repaint: closes the signpost, records nothing.
    public func abandon(_ interval: Interval) {
        signposter.endInterval("resume", interval.state, "abandoned")
    }

    /// `first.frame` at `endedAt`: ends the interval and appends the `resume` line.
    public func end(_ interval: Interval, at endedAt: ContinuousClock.Instant, kind: AddressKind, path: Path,
                    replayedBytes: Int) {
        signposter.endInterval("resume", interval.state, "first.frame \(path.rawValue, privacy: .public)")
        let elapsed = endedAt - interval.started
        let millis = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        let line: [String: Any] = [
            "metric": "resume",
            "at": Int64((interval.startedAt.timeIntervalSince1970 * 1000).rounded()),
            "trigger": interval.trigger.rawValue,
            "address_kind": kind.rawValue,
            "path": path.rawValue,
            "replayed_bytes": replayedBytes,
            "duration_ms": (millis * 1000).rounded() / 1000,
        ]
        append(line)
    }

    private func append(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // One write per line with O_APPEND, 0600.
        let fd = open(url.path(percentEncoded: false), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            logger.error("metrics.jsonl: open failed, errno \(errno, privacy: .public)")
            return
        }
        defer { close(fd) }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        if written != data.count { logger.error("metrics.jsonl: short write") }
    }
}
