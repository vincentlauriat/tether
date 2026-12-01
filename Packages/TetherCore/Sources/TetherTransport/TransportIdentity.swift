import TetherCore
import X509

/// Placeholder for the certificate-backed identity used by the mutual TLS transport.
public struct TransportIdentity: Sendable {
    /// Port the transport listens on by default.
    public let port: UInt16

    public init(port: UInt16 = TetherConstants.tspPort) {
        self.port = port
    }

    /// The X.509 format version the transport issues (v3).
    public static let certificateVersion: Certificate.Version = .v3
}
