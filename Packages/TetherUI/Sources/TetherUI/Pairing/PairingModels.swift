import Foundation
import Observation

/// A pairing code as the Mac UI shows it: the `tether://pair` URI to render as a QR code and its expiry.
/// The URI holds the one-time code: render it, never log it.
public struct PairingCode: Sendable, Equatable {
    public var uri: String
    public var expiresAt: Date

    public init(uri: String, expiresAt: Date) {
        self.uri = uri
        self.expiresAt = expiresAt
    }
}

/// One row of Settings → Devices.
public struct PairedDeviceRow: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var pairedAt: Date

    public init(id: String, name: String, pairedAt: Date) {
        self.id = id
        self.name = name
        self.pairedAt = pairedAt
    }
}

/// What the pairing UI asks of the host: the `host.pairing_issue`, `host.pairing_cancel`, `host.device_list` and
/// `host.device_revoke` requests over the local socket (`docs/protocol/pairing-v1.md` §6). TetherMac adapts its
/// daemon connection to it (story 1.6/1.7).
public protocol PairingControl: Sendable {
    func issuePairingCode() async throws -> PairingCode
    func cancelPairingCode() async throws
    func pairedDevices() async throws -> [PairedDeviceRow]
    func revokeDevice(_ id: String) async throws
}

/// The pairing code panel (EXPERIENCE.md, pairing code panel; UJ-4 step 1): shows the QR with a countdown,
/// issues a new code when it expires, and invalidates the code at once on Esc or Cancel.
@MainActor @Observable
public final class PairingPanelModel {
    public enum Phase: Equatable {
        /// Closed, or cancelled.
        case idle
        /// Waiting for the host to issue a code.
        case issuing
        case showing(PairingCode)
        /// The host could not issue a code.
        case failed(String)
    }

    public private(set) var phase: Phase = .idle
    /// Seconds left on the shown code, rounded up; 0 when nothing is shown.
    public private(set) var secondsLeft = 0

    private let control: any PairingControl
    private let now: @MainActor () -> Date
    private let tickInterval: Duration
    private var ticker: Task<Void, Never>?
    /// Bumped on every open/cancel, so a late answer from an earlier request is dropped.
    private var generation = 0

    public init(control: any PairingControl, tickInterval: Duration = .seconds(1),
                now: @escaping @MainActor () -> Date = { Date() }) {
        self.control = control
        self.tickInterval = tickInterval
        self.now = now
    }

    /// The countdown text, `m:ss`.
    public var countdown: String {
        String(format: "%d:%02d", secondsLeft / 60, secondsLeft % 60)
    }

    /// Opens the panel: issues a code and keeps the countdown running until `cancel()`.
    public func open() async {
        await issue()
        guard ticker == nil else { return }
        let interval = tickInterval
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await self.tick()
            }
        }
    }

    /// Updates the countdown and issues a fresh code once the shown one has expired.
    public func tick() async {
        guard case .showing(let code) = phase else { return }
        let left = code.expiresAt.timeIntervalSince(now())
        if left <= 0 {
            await issue()
        } else {
            secondsLeft = Int(left.rounded(.up))
        }
    }

    /// Esc or Cancel: the panel closes and the host forgets the code at once.
    public func cancel() async {
        ticker?.cancel()
        ticker = nil
        generation += 1
        phase = .idle
        secondsLeft = 0
        try? await control.cancelPairingCode()
    }

    private func issue() async {
        generation += 1
        let request = generation
        phase = .issuing
        secondsLeft = 0
        do {
            let code = try await control.issuePairingCode()
            guard request == generation else { return }
            phase = .showing(code)
            secondsLeft = max(0, Int(code.expiresAt.timeIntervalSince(now()).rounded(.up)))
        } catch {
            guard request == generation else { return }
            phase = .failed("Tether could not create a pairing code.")
        }
    }
}

/// Settings → Devices: the paired list and Remove (revocation closes the device's connections at once, host-side).
@MainActor @Observable
public final class DevicesListModel {
    public private(set) var devices: [PairedDeviceRow] = []
    /// The last failure, for an inline message; cleared by the next success.
    public private(set) var errorMessage: String?

    private let control: any PairingControl

    public init(control: any PairingControl) {
        self.control = control
    }

    public func reload() async {
        do {
            devices = try await control.pairedDevices()
            errorMessage = nil
        } catch {
            errorMessage = "Tether could not read the paired devices."
        }
    }

    /// Remove: revokes the device, then reloads the list.
    public func remove(_ id: String) async {
        do {
            try await control.revokeDevice(id)
            devices.removeAll { $0.id == id }
            errorMessage = nil
        } catch {
            errorMessage = "Tether could not remove this device."
            return
        }
        await reload()
    }
}
