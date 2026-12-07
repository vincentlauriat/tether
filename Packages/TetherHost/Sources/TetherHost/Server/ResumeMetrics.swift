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

/// Host-side resume instrumentation (R10, OKR-2): one `os_signpost` interval per resume and one line in
/// `metrics.jsonl` (`docs/contracts/host-storage.md` §4).
///
/// The interval `resume` begins at `resume.start` (an `Attach`, or a `Hello.resume` cursor, has been handled) and
/// ends at `first.frame` (the first `Replay` or `SnapshotBegin` of that resume has been written to the socket).
final class ResumeMetrics: Sendable {
    /// One resume in flight.
    struct Interval: Sendable {
        let state: OSSignpostIntervalState
        let started: ContinuousClock.Instant
        let startedAt: Date
        let sessionID: WireID
        let deviceID: String
        let fromOutSeq: UInt64
        let trigger: Trigger
    }

    /// What started the resume.
    enum Trigger: String, Sendable {
        case attach
        case hello
    }

    /// How the first frame repainted the client.
    enum Path: String, Sendable {
        case replay
        case snapshot
    }

    let url: URL
    private let signposter = OSSignposter(subsystem: TetherConstants.logSubsystem, category: "resume")
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "metrics")

    init(url: URL) {
        self.url = url
    }

    /// `resume.start`.
    func begin(sessionID: WireID, deviceID: String, fromOutSeq: UInt64, trigger: Trigger) -> Interval {
        let id = signposter.makeSignpostID()
        let state = signposter.beginInterval("resume", id: id, "resume.start \(trigger.rawValue, privacy: .public)")
        return Interval(state: state, started: .now, startedAt: Date(), sessionID: sessionID, deviceID: deviceID,
                        fromOutSeq: fromOutSeq, trigger: trigger)
    }

    /// `first.frame`: ends the interval and appends the `resume` line to `metrics.jsonl`.
    func end(_ interval: Interval, path: Path) {
        signposter.endInterval("resume", interval.state, "first.frame \(path.rawValue, privacy: .public)")
        let elapsed = ContinuousClock.now - interval.started
        let millis = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        let line: [String: Any] = [
            "metric": "resume",
            "at": SessionMeta.unixMillis(interval.startedAt),
            "session_id": interval.sessionID.string,
            "device_id": interval.deviceID,
            "trigger": interval.trigger.rawValue,
            "from_out_seq": interval.fromOutSeq,
            "path": path.rawValue,
            "duration_ms": (millis * 1000).rounded() / 1000,
        ]
        Self.appendLine(line, to: url, logger: logger)
    }

    /// Appends one JSON object as a line of `metrics.jsonl`.
    static func appendLine(_ object: [String: Any], to url: URL, logger: Logger) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return
        }
        data.append(0x0A)
        // 0600 explicitly, never through the umask; one write per line with O_APPEND.
        let fd = open(url.path(percentEncoded: false), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            logger.error("metrics.jsonl: open failed, errno \(errno, privacy: .public)")
            return
        }
        defer { close(fd) }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        if written != data.count {
            logger.error("metrics.jsonl: short write")
        }
    }
}
