import Foundation

/// TSP major-version negotiation (AD-6): the host supports its current major N and N−1.
public enum VersionNegotiation: Sendable, Equatable {
    /// The major version this build speaks.
    public static let current: UInt16 = 1

    /// The majors this build's host accepts: N and N−1 (only 1 in v1).
    public static var hostSupported: [UInt16] {
        current > 1 ? [current, current - 1] : [current]
    }

    /// The highest major in both `clientMin...clientMax` and `hostSupported`.
    ///
    /// Throws `incompatible` when there is none, including when `clientMin > clientMax`.
    public static func negotiate(clientMin: UInt16, clientMax: UInt16,
                                 hostSupported: [UInt16] = hostSupported) throws(TetherError) -> UInt16 {
        guard clientMin <= clientMax,
              let best = hostSupported.filter({ $0 >= clientMin && $0 <= clientMax }).max() else {
            throw .incompatible
        }
        return best
    }

    /// Negotiates from a received `Hello`.
    public static func negotiate(_ hello: Hello, hostSupported: [UInt16] = hostSupported) throws(TetherError) -> UInt16 {
        try negotiate(clientMin: hello.protoMin, clientMax: hello.protoMax, hostSupported: hostSupported)
    }
}
