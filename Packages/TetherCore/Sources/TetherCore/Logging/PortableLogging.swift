#if !canImport(os)
import Foundation

// Stand-ins for `os.Logger` and `os.OSSignposter` where the `os` module does not exist (the Linux host, E05). They
// keep the call sites of the Apple build unchanged: `Logger(subsystem:category:)`, the five levels, and string
// interpolation with `privacy:`. Lines go to standard error, which systemd files in the journal.
//
// Privacy follows `os`: an interpolated value is shown only when marked `.public`; anything else prints
// `<private>`. Debug lines are dropped unless `TETHER_LOG_DEBUG` is set.

/// The privacy of one interpolated value, as in `os.OSLogPrivacy`.
public struct OSLogPrivacy: Sendable, Equatable {
    let isPublic: Bool

    public static let `public` = OSLogPrivacy(isPublic: true)
    public static let `private` = OSLogPrivacy(isPublic: false)
    public static let sensitive = OSLogPrivacy(isPublic: false)
    public static let auto = OSLogPrivacy(isPublic: false)
}

/// A log message built by string interpolation, as in `os.OSLogMessage`.
public struct OSLogMessage: ExpressibleByStringInterpolation, Sendable {
    public struct StringInterpolation: StringInterpolationProtocol, Sendable {
        var text = ""

        public init(literalCapacity: Int, interpolationCount: Int) {
            text.reserveCapacity(literalCapacity + interpolationCount * 8)
        }

        public mutating func appendLiteral(_ literal: String) {
            text += literal
        }

        public mutating func appendInterpolation<Value>(_ value: Value, privacy: OSLogPrivacy = .auto) {
            text += privacy.isPublic ? String(describing: value) : "<private>"
        }
    }

    let text: String

    public init(stringLiteral value: String) {
        text = value
    }

    public init(stringInterpolation: StringInterpolation) {
        text = stringInterpolation.text
    }
}

/// `os.Logger` on platforms without `os`: one line per call on standard error.
public struct Logger: Sendable {
    public let subsystem: String
    public let category: String

    private static let debugEnabled = ProcessInfo.processInfo.environment["TETHER_LOG_DEBUG"] != nil

    public init(subsystem: String, category: String) {
        self.subsystem = subsystem
        self.category = category
    }

    public func debug(_ message: OSLogMessage) {
        guard Self.debugEnabled else { return }
        emit("debug", message)
    }

    public func info(_ message: OSLogMessage) { emit("info", message) }
    public func notice(_ message: OSLogMessage) { emit("notice", message) }
    public func log(_ message: OSLogMessage) { emit("notice", message) }
    public func warning(_ message: OSLogMessage) { emit("warning", message) }
    public func error(_ message: OSLogMessage) { emit("error", message) }
    public func fault(_ message: OSLogMessage) { emit("fault", message) }

    private func emit(_ level: String, _ message: OSLogMessage) {
        FileHandle.standardError.write(Data("\(level) [\(category)] \(message.text)\n".utf8))
    }
}

/// The identifier of one signpost interval.
public struct OSSignpostID: Sendable, Hashable {
    let value: UInt64
}

/// An open signpost interval, as returned by `OSSignposter.beginInterval`.
public struct OSSignpostIntervalState: Sendable {
    let id: OSSignpostID
}

/// `os.OSSignposter` on platforms without `os`: intervals have no viewer there, so begin and end only keep the ids.
/// The resume and approval metrics also write their own log lines, which do reach the journal.
public struct OSSignposter: Sendable {
    private static let next = IDCounter()

    public init(subsystem: String, category: String) {}

    public func makeSignpostID() -> OSSignpostID {
        OSSignpostID(value: Self.next.take())
    }

    public func beginInterval(_ name: StaticString, id: OSSignpostID, _ message: OSLogMessage = "")
        -> OSSignpostIntervalState {
        OSSignpostIntervalState(id: id)
    }

    public func endInterval(_ name: StaticString, _ state: OSSignpostIntervalState, _ message: OSLogMessage = "") {}
}

private final class IDCounter: @unchecked Sendable {
    // `@unchecked`: `value` is only touched under `lock`.
    private let lock = NSLock()
    private var value: UInt64 = 0

    func take() -> UInt64 {
        lock.withLock {
            value += 1
            return value
        }
    }
}
#endif
