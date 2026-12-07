import Foundation
import Synchronization
#if canImport(os)
import os
#endif
import TetherCore
import TetherTransport

/// Why a pairing attempt failed. Every case leaves the device's stores unchanged.
public enum PairingFailure: Error, Sendable, Equatable {
    /// Not a `tether://pair` URI, or a malformed one (the QR of something else).
    case notPairingCode
    /// A `tether://pair` URI of a protocol version this build does not speak.
    case unsupportedVersion
    /// The code's `exp` has passed (checked locally first, then by the host).
    case expired
    /// The host says the code was already used.
    case alreadyUsed
    /// The host has no live code: it refused the handshake (its pairing window closes once the code is used,
    /// cancelled, replaced or expired) or answered `no pairing code is live`.
    case noLiveCode
    /// The host says the proof did not verify.
    case refused
    /// No address completed a TLS handshake with the pinned SPKI: unreachable, or a host whose certificate does not
    /// match the QR (which therefore never received a proof).
    case unreachable
    /// The host answered something other than `PairAccepted` for this device and host.
    case unexpectedAnswer
    /// The pairing succeeded but the device could not store it.
    case storage
}

/// The device half of `docs/protocol/pairing-v1.md`: parse the scanned URI, dial its addresses pinning the QR's
/// SPKI, send `PairComplete` with the proof of §4, and store the host only on `PairAccepted`.
///
/// The URI and the one-time code are never logged, stored or put in an error.
public struct DevicePairing: Sendable {
    public let identity: TLSIdentity
    public let store: PairedHostStore
    public let deviceName: String
    public var now: @Sendable () -> Date
    public var stagger: Duration
    public var timeout: Duration

    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "pairing")

    public init(identity: TLSIdentity, store: PairedHostStore, deviceName: String,
                now: @escaping @Sendable () -> Date = { Date() }, stagger: Duration = AddressRace.stagger,
                timeout: Duration = .seconds(10)) {
        self.identity = identity
        self.store = store
        self.deviceName = deviceName
        self.now = now
        self.stagger = stagger
        self.timeout = timeout
    }

    /// Parses `uri` without contacting anything.
    public static func invitation(from uri: String) throws(PairingFailure) -> PairingInvitation {
        let invitation: PairingInvitation
        do {
            invitation = try PairingInvitation(uri: uri.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            if case .unsupportedVersion = error { throw .unsupportedVersion }
            throw .notPairingCode
        }
        // `host` must be the id of `spki` (pairing-v1 §2).
        guard PeerID.of(spkiHash: invitation.hostSPKI) == invitation.hostID else { throw .notPairingCode }
        return invitation
    }

    /// The name a host gets when neither its QR nor its `Welcome` names it (an older host).
    public static let defaultHostName = "Mac"

    /// Pairs with the host of `uri` and stores it under the QR's `name` (else "Mac"). Returns the stored host.
    public func pair(uri: String) async throws(PairingFailure) -> PairedHost {
        let invitation = try Self.invitation(from: uri)
        guard Int64(now().timeIntervalSince1970) < invitation.expiresAt else { throw .expired }

        let connection: TLSConnection
        do {
            connection = try await AddressRace.connect(addresses: invitation.addresses, port: invitation.port,
                                                       identity: identity, hostPin: invitation.hostSPKI,
                                                       stagger: stagger, timeout: timeout)
        } catch {
            logger.notice("pairing: no address completed the handshake")
            throw .unreachable
        }
        defer { connection.close() }

        let nonce = PairingProof.randomBytes()
        let proof: Data
        do {
            proof = try PairingProof.compute(otp: invitation.otp, hostSPKI: invitation.hostSPKI,
                                             deviceSPKI: identity.spkiHash, nonce: nonce)
        } catch {
            throw .notPairingCode
        }
        let request = TSPMessage.pairComplete(PairComplete(deviceName: deviceName, nonce: Base64URLBytes(nonce),
                                                           proof: Base64URLBytes(proof)))
        do {
            try await connection.write(try request.encodedFrame())
        } catch {
            throw .noLiveCode
        }

        let accepted = try await answer(on: connection)
        guard accepted.hostID == invitation.hostID, accepted.deviceID == identity.id else { throw .unexpectedAnswer }
        let host = PairedHost(hostID: invitation.hostID, name: invitation.hostName ?? Self.defaultHostName,
                              addresses: invitation.addresses,
                              port: invitation.port, pairedAt: accepted.pairedAt)
        do {
            try store.save(host, pin: invitation.hostSPKI)
        } catch {
            throw .storage
        }
        logger.info("paired with host \(host.hostID, privacy: .public)")
        return host
    }

    /// The host's single answer: `PairAccepted`, or `Error(pair.failed)` mapped by the contract's messages (§5).
    /// A connection that ends without a frame was refused in the handshake: no live code. A host that stays silent
    /// past `timeout` is unreachable (the connection is closed, never left waiting).
    private func answer(on connection: TLSConnection) async throws(PairingFailure) -> PairAccepted {
        let expired = Mutex(false)
        let timeout = timeout
        let timer = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            expired.withLock { $0 = true }
            connection.close()
        }
        defer { timer.cancel() }
        var decoder = FrameDecoder()
        while let data = await connection.read() {
            decoder.append(data)
            let message: TSPMessage?
            do {
                message = try decoder.next()
            } catch {
                throw .unexpectedAnswer
            }
            guard let message else { continue }
            switch message {
            case .pairAccepted(let accepted):
                return accepted
            case .error(let error):
                throw Self.failure(for: error)
            default:
                throw .unexpectedAnswer
            }
        }
        if expired.withLock({ $0 }) { throw .unreachable }
        throw .noLiveCode
    }

    /// Maps a host refusal to a failure; the messages are fixed by `pairing-v1.md` §5.
    static func failure(for error: ProtocolError) -> PairingFailure {
        guard error.code == TetherError.pairingFailed.wireCode else { return .unexpectedAnswer }
        switch error.message {
        case "the pairing code expired": return .expired
        case "the pairing code was already used": return .alreadyUsed
        case "no pairing code is live": return .noLiveCode
        default: return .refused // "the pairing proof did not verify", "the host could not record the device"
        }
    }
}
