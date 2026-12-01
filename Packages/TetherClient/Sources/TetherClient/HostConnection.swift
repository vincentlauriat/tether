import TetherCore
import TetherTransport

/// Placeholder for the client's connection to a paired host. Later stories add connect, resume and replay.
public actor HostConnection {
    /// Port the client dials on the host.
    public nonisolated let port: UInt16

    public init(port: UInt16 = TetherConstants.tspPort) {
        self.port = port
    }

    /// Transport identity the connection will present.
    public var transportIdentity: TransportIdentity {
        TransportIdentity(port: port)
    }
}
