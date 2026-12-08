#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
#if canImport(os)
import os
#endif
import Synchronization
import TetherCore
import TetherTransport

/// Why a pairing attempt was refused (`docs/protocol/pairing-v1.md` §5). On the wire every case is
/// `Error(pair.failed)`; the message names the case and never the code.
public enum PairingError: Error, Sendable, Equatable {
    /// No code is live: none was issued, or it was cancelled.
    case noLiveCode
    /// The live code is older than its lifetime (5 minutes).
    case expired
    /// The code already paired a device, or reached its failed-attempt limit.
    case alreadyUsed
    /// The proof does not verify for this code, this host and the device's TLS certificate.
    case invalidProof
    /// `devices.json` could not be read or written.
    case storage(errno: Int32)

    /// The `Error.message` sent to the device.
    public var message: String {
        switch self {
        case .noLiveCode: "no pairing code is live"
        case .expired: "the pairing code expired"
        case .alreadyUsed: "the pairing code was already used"
        case .invalidProof: "the pairing proof did not verify"
        case .storage: "the host could not record the device"
        }
    }
}

/// One paired device, as `devices.json` stores it (`host-storage.md` §4).
public struct PairedDevice: Sendable, Equatable, Codable {
    /// Base32 id of `spki` (AD-9).
    public var deviceID: String
    /// SHA-256 of the device certificate's SubjectPublicKeyInfo: the pin the TLS listener checks.
    public var spki: Data
    public var name: String
    public var pairedAt: Date
    /// The device's APNs registration (`PushRegister`, E03 story 4), if it sent one.
    public var push: PushRegistration?

    public init(deviceID: String, spki: Data, name: String, pairedAt: Date, push: PushRegistration? = nil) {
        self.deviceID = deviceID
        self.spki = spki
        self.name = name
        self.pairedAt = pairedAt
        self.push = push
    }

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case spki, name
        case pairedAt = "paired_at"
        case push
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try container.decode(String.self, forKey: .deviceID)
        spki = try container.decode(Base64URLBytes.self, forKey: .spki).data
        name = try container.decode(String.self, forKey: .name)
        pairedAt = try container.decode(Date.self, forKey: .pairedAt)
        // A push record this build cannot read must not lock the owner out of his paired devices: drop it, and the
        // device registers again on its next connection.
        push = (try? container.decodeIfPresent(PushRegistration.self, forKey: .push)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(deviceID, forKey: .deviceID)
        try container.encode(Base64URLBytes(spki), forKey: .spki)
        try container.encode(name, forKey: .name)
        try container.encode(pairedAt, forKey: .pairedAt)
        try container.encodeIfPresent(push, forKey: .push)
    }

    /// The wire record (`host.devices`).
    public var info: PairedDeviceInfo {
        PairedDeviceInfo(deviceID: deviceID, name: name, pairedAt: SessionMeta.unixMillis(pairedAt))
    }
}

/// The single live pairing code, readable synchronously by the TLS verify block (which cannot await an actor).
///
/// At most one code exists; issuing a new one replaces it. A code is consumed by its first successful
/// `PairComplete` (one QR pairs one device) or by its `maxFailedAttempts`-th failed one. The code is 128 random
/// bits, so a handful of wrong proofs gives no useful online guessing; they only keep one stray attempt (a
/// mistyped or stale QR) from forcing the owner to issue a new code.
public final class PairingWindow: Sendable {
    /// Failed `PairComplete` attempts a code survives; the last one consumes it.
    public static let maxFailedAttempts = 5

    private enum State {
        case idle
        case live(otp: Data, expiresAt: Date, failures: Int)
        case used
    }

    private let state = Mutex(State.idle)
    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date) {
        self.now = now
    }

    /// True while a code is live and unexpired: the listener then admits unknown certificates.
    public func isOpen() -> Bool {
        let now = now()
        return state.withLock { state in
            if case .live(_, let expiresAt, _) = state { return now < expiresAt }
            return false
        }
    }

    func open(otp: Data, expiresAt: Date) {
        state.withLock { $0 = .live(otp: otp, expiresAt: expiresAt, failures: 0) }
    }

    func close() {
        state.withLock { $0 = .idle }
    }

    /// Runs one attempt against the live code: `verify` gets the code and says whether the proof holds. Success
    /// consumes the code; a failure counts, and the `maxFailedAttempts`-th consumes it. Checked and committed in
    /// one locked step, so two racing attempts can never both succeed.
    func attempt(_ verify: (Data) -> Bool) throws(PairingError) {
        let now = now()
        let result: Result<Void, PairingError> = state.withLock { state in
            switch state {
            case .idle:
                return .failure(.noLiveCode)
            case .used:
                return .failure(.alreadyUsed)
            case .live(let otp, let expiresAt, let failures):
                guard now < expiresAt else {
                    state = .idle
                    return .failure(.expired)
                }
                if verify(otp) {
                    state = .used
                    return .success(())
                }
                let failed = failures + 1
                state = failed >= Self.maxFailedAttempts ? .used : .live(otp: otp, expiresAt: expiresAt, failures: failed)
                return .failure(.invalidProof)
            }
        }
        try result.get()
    }
}

/// Owns pairing (AD-9, AD-14): the live code, `devices.json` and the pinned SPKIs the TLS listener reads.
///
/// Order of a successful pairing: verify the proof against the live code and the TLS-verified device SPKI (which
/// consumes the code), write `devices.json` atomically, then pin. A failed write pins nothing. Revocation unpins
/// first, then rewrites the file.
public actor PairingStore {
    /// Lifetime of a pairing code (AD-9).
    public static let codeLifetime: Duration = .seconds(300)
    /// Longest device name kept, in characters.
    public static let maxNameLength = 64

    /// Pins of the paired devices; hand it to the TLS listener.
    public nonisolated let peers = PinnedPeers()
    /// The pairing gate; hand `window.isOpen` to the TLS listener.
    public nonisolated let window: PairingWindow
    public nonisolated let hostID: String
    public nonisolated let hostSPKI: Data

    private let storage: HostStorage
    private let now: @Sendable () -> Date
    private let lifetime: Duration
    private var paired: [PairedDevice] = []
    /// When each device last completed `Hello`/`Welcome` since tetherd started (kept in memory, not in the file).
    private var lastSeen: [String: Date] = [:]
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "pairing")

    /// - Parameters:
    ///   - hostID: `TLSIdentity.id` of the host.
    ///   - hostSPKI: `TLSIdentity.spkiHash` of the host.
    ///   - now: the clock (tests move it past the code lifetime).
    public init(storage: HostStorage, hostID: String, hostSPKI: Data, lifetime: Duration = PairingStore.codeLifetime,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.storage = storage
        self.hostID = hostID
        self.hostSPKI = hostSPKI
        self.lifetime = lifetime
        self.now = now
        window = PairingWindow(now: now)
    }

    /// Reads `devices.json` (a missing file means no device) and pins every device in it.
    public func load() throws(PairingError) {
        let data: Data
        do {
            data = try Data(contentsOf: storage.devicesURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            paired = []
            return
        } catch {
            throw .storage(errno: EIO)
        }
        do {
            paired = try HostJSON.decoder().decode(DevicesFile.self, from: data).devices
        } catch {
            logger.error("devices.json is not valid")
            throw .storage(errno: EINVAL)
        }
        for device in paired {
            peers.insert(device.spki)
        }
    }

    /// The paired devices, oldest first.
    public func devices() -> [PairedDevice] {
        paired
    }

    /// The wire records of the paired devices (`host.devices`), with `last_seen_at` once a device has connected.
    public func deviceInfos() -> [PairedDeviceInfo] {
        paired.map { device in
            var info = device.info
            info.lastSeenAt = lastSeen[device.deviceID].map(SessionMeta.unixMillis)
            return info
        }
    }

    /// A paired device completed `Hello`/`Welcome` now.
    public func markSeen(_ deviceID: String) {
        guard paired.contains(where: { $0.deviceID == deviceID }) else { return }
        lastSeen[deviceID] = now()
    }

    /// Issues a fresh code, replacing any live one, and returns the QR content (with the host's display name).
    public func issue(addresses: [String], port: UInt16, hostName: String? = nil) -> PairingInvitation {
        let otp = PairingProof.randomBytes()
        let expiry = now().addingTimeInterval(Self.seconds(lifetime))
        window.open(otp: otp, expiresAt: expiry)
        logger.info("pairing code issued")
        return PairingInvitation(hostID: hostID, hostSPKI: hostSPKI, addresses: addresses, port: port, otp: otp,
                                 expiresAt: Int64(expiry.timeIntervalSince1970.rounded(.down)), hostName: hostName)
    }

    /// Invalidates the live code at once (Esc or Cancel on the pairing panel).
    public func cancel() {
        window.close()
        logger.info("pairing code cancelled")
    }

    /// Checks one `PairComplete` from a pairing-mode connection whose verified certificate has pin `devicePin`, and
    /// records the device on success. A device already paired under `devicePin` (a re-pair) gets the new name and
    /// `paired_at` and keeps its push registration.
    public func complete(_ request: PairComplete, devicePin: Data) throws(PairingError) -> PairedDevice {
        let hostSPKI = hostSPKI
        do {
            try window.attempt { otp in
                PairingProof.isValid(request.proof.data, otp: otp, hostSPKI: hostSPKI, deviceSPKI: devicePin,
                                     nonce: request.nonce.data)
            }
        } catch .invalidProof {
            logger.notice("pairing refused: proof did not verify")
            throw .invalidProof
        }
        let device = PairedDevice(deviceID: PeerID.of(spkiHash: devicePin), spki: devicePin,
                                  name: Self.cleanName(request.deviceName), pairedAt: now(),
                                  push: paired.first(where: { $0.spki == devicePin })?.push)
        var updated = paired.filter { $0.spki != devicePin }
        updated.append(device)
        try write(updated)
        paired = updated
        peers.insert(devicePin)
        logger.info("paired device \(device.deviceID, privacy: .public)")
        return device
    }

    /// Deletes a device and unpins it, so its next handshake fails. Returns the removed record, if any. The caller
    /// closes the device's live connections.
    @discardableResult
    public func revoke(_ deviceID: String) throws(PairingError) -> PairedDevice? {
        guard let device = paired.first(where: { $0.deviceID == deviceID }) else { return nil }
        peers.remove(device.spki)
        let updated = paired.filter { $0.deviceID != deviceID }
        paired = updated
        lastSeen[deviceID] = nil
        try write(updated)
        logger.info("revoked device \(deviceID, privacy: .public)")
        return device
    }

    // MARK: - Push tokens (E03 story 4)

    /// Records `registration` for a paired device, replacing its previous one. Returns false for an unknown device.
    @discardableResult
    public func registerPush(deviceID: String, _ registration: PushRegistration) throws(PairingError) -> Bool {
        guard let index = paired.firstIndex(where: { $0.deviceID == deviceID }) else { return false }
        guard paired[index].push != registration else { return true }
        var updated = paired
        updated[index].push = registration
        try write(updated)
        paired = updated
        logger.info("push token registered for device \(deviceID, privacy: .public)")
        return true
    }

    /// Marks `token` invalid for `deviceID` (APNs answered `BadDeviceToken`, `Unregistered`, …): the device no
    /// longer counts as reachable by push until it registers again.
    public func invalidatePush(deviceID: String, token: String, at date: Date) throws(PairingError) {
        guard let index = paired.firstIndex(where: { $0.deviceID == deviceID }),
              let push = paired[index].push, push.token == token, push.invalidAt == nil else { return }
        var updated = paired
        updated[index].push?.invalidAt = date
        try write(updated)
        paired = updated
        logger.notice("push token of device \(deviceID, privacy: .public) marked invalid")
    }

    /// Every paired device with a valid push token.
    public func pushTargets() -> [PushTarget] {
        paired.compactMap { device in
            guard let push = device.push, push.invalidAt == nil else { return nil }
            return PushTarget(deviceID: device.deviceID, token: push.token, environment: push.environment,
                              bundleID: push.bundleID)
        }
    }

    private func write(_ devices: [PairedDevice]) throws(PairingError) {
        let data: Data
        do {
            data = try HostJSON.encoder().encode(DevicesFile(devices: devices))
        } catch {
            throw .storage(errno: EINVAL)
        }
        do {
            try HostStorage.writeAtomically(data, to: storage.devicesURL)
        } catch {
            if case .storage(_, let code) = error { throw .storage(errno: code) }
            throw .storage(errno: EIO)
        }
    }

    static func cleanName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        let cleaned = String(trimmed.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
            .map(Character.init).prefix(maxNameLength))
        return cleaned.isEmpty ? "Device" : cleaned
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}

/// `devices.json`.
struct DevicesFile: Codable {
    var devices: [PairedDevice]
}
