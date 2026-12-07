import Foundation
import Synchronization
import TetherCore

// Transport types shared by every host and client, whatever the TLS stack underneath: Network.framework on Apple
// platforms (`TLSTransport.swift`), SwiftNIO + NIOSSL for the Linux host (TetherHost's `NIOTLSListener`).

/// Errors of the mutual-TLS transport.
public enum TLSTransportError: Error, Sendable, Equatable {
    /// The TLS parameters could not be built from the identity.
    case identity(TLSIdentityError)
    /// The listener could not start (port in use, invalid port, …).
    case listener(String)
    /// The connection failed before `.ready`: refused, or the TLS handshake was rejected by either side.
    case handshake(String)
    /// The connection did not reach `.ready` in time.
    case timeout
}

/// The SPKI pins a side accepts, read by the TLS verify block at every handshake (so a removal applies to the very
/// next connection). The host's instance is its paired-device list; story 1.9 keeps it in step with pairing.
public final class PinnedPeers: Sendable {
    private let pins: Mutex<Set<Data>>

    public init<Pins: Sequence<Data>>(_ pins: Pins = [Data]()) {
        self.pins = Mutex(Set(pins))
    }

    public func contains(_ pin: Data) -> Bool {
        pins.withLock { $0.contains(pin) }
    }

    public func insert(_ pin: Data) {
        _ = pins.withLock { $0.insert(pin) }
    }

    /// Removes a pin (revocation): later handshakes presenting it fail.
    public func remove(_ pin: Data) {
        _ = pins.withLock { $0.remove(pin) }
    }

    public var all: Set<Data> {
        pins.withLock { $0 }
    }
}

/// How the host admitted a TLS peer.
public enum TLSAdmission: Sendable, Equatable {
    /// The peer's SPKI is pinned (a paired device; on the client side, the expected host).
    case pinned
    /// The peer's SPKI is unknown and was admitted only because a pairing code is live (story 1.9): the connection
    /// may carry `PairComplete` and nothing else.
    case pairing
}

/// How a `TLSConnection`'s stream ended.
public enum TLSEnd: Sendable, Equatable {
    /// Still open (or closed locally before any read ended).
    case open
    /// The peer closed cleanly, or the transport failed (reset, timeout, network gone): nothing says why.
    case closed
    /// The peer ended the session with a TLS alert. In TLS 1.3 this is how a host that no longer pins this device
    /// refuses it: its verify block rejects the client certificate after the client is already `.ready` (pitfall 1).
    case tlsAlert(Int32)
}

/// A value set at most once, readable from any thread.
final class Box<Value>: @unchecked Sendable {
    // `@unchecked`: `stored` is only touched under `lock`.
    private let lock = NSLock()
    private var stored: Value?

    /// Stores `value` unless a value is already stored; true when it was stored.
    @discardableResult
    func setIfEmpty(_ value: Value) -> Bool {
        lock.withLock {
            guard stored == nil else { return false }
            stored = value
            return true
        }
    }

    var value: Value? { lock.withLock { stored } }
}

/// Where and how a host's TLS listener binds and advertises.
public struct TLSListenerConfiguration: Sendable {
    /// TCP port; 0 picks an ephemeral port (tests).
    public var port: UInt16
    /// Bind 127.0.0.1 only (tests, smoke runs); the host listens on all interfaces.
    public var loopbackOnly: Bool
    /// Bind this one address instead of every interface (the Linux host binds its Tailscale address, so a server
    /// with a public IP never exposes the pairing window to the internet). Ignored when `loopbackOnly`.
    public var bindAddress: String?
    /// Bonjour service name; `nil` lets the system use the computer name. Ignored when `advertise` is false.
    public var serviceName: String?
    /// Advertise `_tether._tcp`.
    public var advertise: Bool
    /// A connection not established by then is cancelled.
    public var handshakeTimeout: Duration
    /// The Bonjour TXT record (`id=<host_id>`, tsp-v1 §1), so a client dials only the services of hosts it is
    /// paired with.
    public var txtRecord: [String: String]

    public init(port: UInt16 = TetherConstants.tspPort, loopbackOnly: Bool = false, serviceName: String? = nil,
                advertise: Bool = true, handshakeTimeout: Duration = .seconds(10),
                txtRecord: [String: String] = [:], bindAddress: String? = nil) {
        self.port = port
        self.loopbackOnly = loopbackOnly
        self.serviceName = serviceName
        self.advertise = advertise
        self.handshakeTimeout = handshakeTimeout
        self.txtRecord = txtRecord
        self.bindAddress = bindAddress
    }
}
