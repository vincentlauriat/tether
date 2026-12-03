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

/// Where Copy Pairing Link puts the `tether://pair` URI (UXQ-3 fallback when the device cannot scan). The Mac writes it
/// to the general pasteboard marked concealed and transient, so clipboard managers skip it; Universal Clipboard
/// carries it to the owner's iPhone. Behind a protocol so tests never touch the real pasteboard.
@MainActor
public protocol PairingLinkClipboard: AnyObject {
    /// Writes the link; returns a token identifying this write (the pasteboard's change count).
    func write(_ link: String) -> Int
    /// Clears the pasteboard only if it still holds the write identified by `token` (nothing copied since).
    func clear(ifUnchangedSince token: Int)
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
        /// A device paired with the shown code (the host consumed it). The owner sees who, and can remove it.
        case paired(PairedDeviceRow)
    }

    /// The success line, with the way back if the device is not the owner's.
    public static func pairedText(_ device: PairedDeviceRow) -> String {
        "Paired with \(device.name)."
    }

    public static let notYoursText = "Not yours? Remove it in Settings → Devices."

    public private(set) var phase: Phase = .idle
    /// Seconds left on the shown code, rounded up; 0 when nothing is shown.
    public private(set) var secondsLeft = 0

    private let control: any PairingControl
    private let now: @MainActor () -> Date
    private let tickInterval: Duration
    private var ticker: Task<Void, Never>?
    /// Bumped on every open/cancel, so a late answer from an earlier request is dropped.
    private var generation = 0
    /// Device ids paired before the code was shown; `nil` until the host answered `host.device_list`. A new id while
    /// a code is shown means the code was used: codes exist only while this panel is open (closing cancels them).
    private var knownDevices: Set<String>?
    /// Between `open()` and `cancel()`.
    private var isOpen = false

    /// One entry per pairing: a device that pairs again keeps its id (its SPKI) but gets a new `paired_at`.
    private static func pairings(_ rows: [PairedDeviceRow]) -> Set<String> {
        Set(rows.map { "\($0.id) \($0.pairedAt.timeIntervalSince1970)" })
    }
    /// Called once when a device pairs with the shown code (TetherMac reloads Settings → Devices).
    @ObservationIgnored public var onPaired: (@MainActor (PairedDeviceRow) -> Void)?
    private let clipboard: (any PairingLinkClipboard)?
    /// The write token of the link copied for the shown code; `nil` when nothing of ours is on the pasteboard.
    private var copiedToken: Int?

    public init(control: any PairingControl, clipboard: (any PairingLinkClipboard)? = nil,
                tickInterval: Duration = .seconds(1), now: @escaping @MainActor () -> Date = { Date() }) {
        self.control = control
        self.clipboard = clipboard
        self.tickInterval = tickInterval
        self.now = now
    }

    /// Whether Copy Pairing Link is offered (a code is shown and a clipboard is available).
    public var canCopyLink: Bool {
        guard clipboard != nil, case .showing = phase else { return false }
        return true
    }

    /// Whether the shown code's link is on the pasteboard ("Copied").
    public var linkCopied: Bool { copiedToken != nil }

    /// Copies the shown code's link. It is the QR's exact content: single use, gone with the code.
    public func copyLink() {
        guard let clipboard, case .showing(let code) = phase else { return }
        copiedToken = clipboard.write(code.uri)
    }

    /// The app is quitting: windows do not close on terminate, so `cancel()` never runs. Takes the link off the
    /// pasteboard synchronously (the host's code still expires on its own within 5 minutes).
    public func appWillTerminate() {
        clearCopiedLink()
    }

    /// The code the link carries is gone (expired, re-issued, cancelled): take the link off the pasteboard unless the
    /// owner copied something else since.
    private func clearCopiedLink() {
        guard let token = copiedToken else { return }
        copiedToken = nil
        clipboard?.clear(ifUnchangedSince: token)
    }

    /// The countdown text, `m:ss`.
    public var countdown: String {
        String(format: "%d:%02d", secondsLeft / 60, secondsLeft % 60)
    }

    /// Opens the panel: issues a code and keeps the countdown running until `cancel()`.
    public func open() async {
        isOpen = true
        knownDevices = (try? await control.pairedDevices()).map(Self.pairings)
        // Esc while the host answered: the panel is closed, issue nothing.
        guard isOpen else { return }
        await issue()
        guard isOpen, ticker == nil else { return }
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
        guard case .showing = phase else { return }
        if await detectPairing() { return }
        guard case .showing(let code) = phase else { return }
        let left = code.expiresAt.timeIntervalSince(now())
        if left <= 0 {
            await issue()
        } else {
            secondsLeft = Int(left.rounded(.up))
        }
    }

    /// Polls `host.device_list` (local socket) for a device that was not paired when the panel opened.
    private func detectPairing() async -> Bool {
        let request = generation
        guard let rows = try? await control.pairedDevices(), request == generation,
              case .showing = phase else { return false }
        guard let known = knownDevices else {
            knownDevices = Self.pairings(rows)
            return false
        }
        guard let device = rows.first(where: { !known.contains(Self.pairings([$0]).first ?? "") }) else { return false }
        knownDevices = known.union(Self.pairings(rows))
        clearCopiedLink()
        ticker?.cancel()
        ticker = nil
        phase = .paired(device)
        secondsLeft = 0
        onPaired?(device)
        return true
    }

    /// Esc or Cancel: the panel closes and the host forgets the code at once.
    public func cancel() async {
        isOpen = false
        ticker?.cancel()
        ticker = nil
        generation += 1
        clearCopiedLink()
        phase = .idle
        secondsLeft = 0
        try? await control.cancelPairingCode()
    }

    private func issue() async {
        generation += 1
        clearCopiedLink()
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
