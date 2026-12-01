import NIOHTTP1
import os
import TetherCore
import TetherTransport

/// Entry point of the host daemon (`tetherd`). Later stories add sessions, listeners and pairing.
public enum HostDaemon {
    /// `os.Logger` category used by the host module.
    public static let logCategory = "host"

    /// HTTP version the loopback hook listener will speak.
    public static let hookHTTPVersion: HTTPVersion = .http1_1

    private static let logger = Logger(subsystem: TetherConstants.logSubsystem, category: logCategory)

    /// Boots the daemon. For now it only records that it started and returns.
    public static func boot() {
        logger.info("tetherd booted")
    }
}
