import Foundation
import Observation
import TetherClient
import TetherCore
import TetherTransport

// The iPhone/iPad side of UJ-4 (E02 story 2.1): the pairing flow, the paired-host list and the Face ID gate.
// Views live in TetheriOS; these models hold the behaviour so `swift test` covers it.

extension PairingFailure {
    /// The one plain sentence the pairing screen shows (EXPERIENCE.md, UJ-4 failure paths). Never names the code.
    public var sentence: String {
        switch self {
        case .notPairingCode: "This isn't a Tether pairing code. Scan the code in Settings → Devices on your Mac."
        case .unsupportedVersion: "This code needs a newer version of Tether."
        case .expired: "This code expired. Show a new one on your Mac."
        case .alreadyUsed: "This code was already used. Show a new one on your Mac."
        case .noLiveCode: "This code is no longer valid. Show a new one on your Mac."
        case .refused: "Your Mac refused this code. Show a new one and scan again."
        case .unreachable:
            "Tether couldn't reach your Mac. Check that it's awake and on the same Wi-Fi or on Tailscale."
        case .unexpectedAnswer: "Your Mac answered something Tether didn't expect. Try again."
        case .storage: "Tether couldn't save this pairing on this device."
        }
    }
}

/// What the pairing flow asks of TetherClient.
public protocol DevicePairingService: Sendable {
    func pairDevice(uri: String) async throws(PairingFailure) -> PairedHost
}

extension DevicePairing: DevicePairingService {
    public func pairDevice(uri: String) async throws(PairingFailure) -> PairedHost {
        try await pair(uri: uri)
    }
}

/// Camera permission, asked only when the owner taps Scan (EXPERIENCE.md, permission states).
public enum CameraPermission: Sendable, Equatable {
    case authorized
    case notDetermined
    case denied
}

public protocol CameraAccess: Sendable {
    func status() -> CameraPermission
    /// Shows the system prompt; true when granted.
    func request() async -> Bool
}

/// The pairing flow: welcome → camera permission → scanner → pairing → "Paired with {host}" or one sentence.
@MainActor @Observable
public final class DevicePairingModel {
    public enum Phase: Equatable {
        case welcome
        /// The camera is live.
        case scanning
        /// The camera is denied: explain why scanning is needed, link to Settings.
        case cameraDenied
        case pairing
        case paired(PairedHost)
        /// One plain sentence; nothing was stored.
        case failed(String)
    }

    public static let title = "Pair with your Mac"
    public static let scanButton = "Scan code on your Mac"
    public static let footnote = "Tether connects directly. No account, no cloud."
    public static let cameraDeniedText =
        "Tether needs the camera to scan the pairing code your Mac shows. Turn on Camera for Tether in Settings."

    public private(set) var phase: Phase = .welcome

    private let service: any DevicePairingService
    private let camera: any CameraAccess
    /// Called once a host is stored.
    public var onPaired: (@MainActor (PairedHost) -> Void)?

    public init(service: any DevicePairingService, camera: any CameraAccess) {
        self.service = service
        self.camera = camera
    }

    /// "Scan code on your Mac": asks the camera permission now (never earlier), then starts the scanner.
    public func scanTapped() async {
        switch camera.status() {
        case .authorized:
            phase = .scanning
        case .notDetermined:
            phase = await camera.request() ? .scanning : .cameraDenied
        case .denied:
            phase = .cameraDenied
        }
    }

    /// The scanner read `text` (or a DEBUG build injected it). Pairs once; later reads are ignored while busy.
    public func scanned(_ text: String) async {
        guard phase != .pairing else { return }
        if case .paired = phase { return }
        phase = .pairing
        do {
            let host = try await service.pairDevice(uri: text)
            phase = .paired(host)
            onPaired?(host)
        } catch {
            phase = .failed(error.sentence)
        }
    }

    /// Back to the welcome (Cancel, or Try again after a failure).
    public func reset() {
        phase = .welcome
    }

    /// "Paired with {host}".
    public static func pairedText(_ host: PairedHost) -> String {
        "Paired with \(host.name)"
    }
}

/// How a paired host answered the last connection attempt.
public enum HostStatus: Sendable, Equatable {
    case connecting
    case connected(sessions: Int)
    /// No stored address completed a handshake.
    case offline
    /// The host refused this device: removed on the Mac.
    case revoked
}

/// Connects to a paired host and reports the outcome; keeps the live connection.
public protocol HostConnector: Sendable {
    func connect(_ host: PairedHost) async -> HostStatus
    func disconnect(_ hostID: String) async
    /// The connection `connect` left open for `hostID`, for the host's session list and terminal.
    func liveConnection(_ hostID: String) async -> HostConnection?
}

extension HostConnector {
    public func liveConnection(_ hostID: String) async -> HostConnection? { nil }
}

/// What the host list needs from the device's stores.
public protocol PairedHostDirectory: Sendable {
    func pairedHosts() throws -> [PairedHost]
    func removeHost(_ hostID: String) throws
    func markRevoked(_ hostID: String, _ revoked: Bool) throws
}

extension PairedHostStore: PairedHostDirectory {
    public func pairedHosts() throws -> [PairedHost] { try hosts() }
    public func removeHost(_ hostID: String) throws { try remove(hostID) }
    public func markRevoked(_ hostID: String, _ revoked: Bool) throws { try setRevoked(hostID, revoked) }
}

/// The paired hosts and their connection state; Settings → Remove; the revoked state.
@MainActor @Observable
public final class PairedHostsModel {
    public struct Row: Equatable, Identifiable {
        public var host: PairedHost
        public var status: HostStatus
        public var id: String { host.hostID }
    }

    public private(set) var rows: [Row] = []
    /// The last store failure, as a sentence.
    public private(set) var errorMessage: String?
    /// One link per paired host: its sessions and terminal (story 2.2).
    public private(set) var links: [String: RemoteHostLink] = [:]

    private let directory: any PairedHostDirectory
    private let connector: any HostConnector

    public init(directory: any PairedHostDirectory, connector: any HostConnector) {
        self.directory = directory
        self.connector = connector
    }

    public var isEmpty: Bool { rows.isEmpty }

    /// The link of `hostID` (created on first use, renamed with the host).
    public func link(_ hostID: String) -> RemoteHostLink? {
        links[hostID]
    }

    /// The first host that removed this device: the app shows the full-screen revoked state for it.
    public var revokedHost: PairedHost? {
        rows.first { $0.status == .revoked }?.host
    }

    /// "This {device} was removed from {host}."
    public static func revokedText(device: String, host: PairedHost) -> String {
        "This \(device) was removed from \(host.name)."
    }

    /// Re-reads the stores; a host marked revoked shows as revoked without dialling it.
    public func reload() {
        do {
            let hosts = try directory.pairedHosts()
            rows = hosts.map { host in
                let previous = rows.first { $0.id == host.hostID }?.status
                return Row(host: host, status: host.revoked ? .revoked : (previous ?? .connecting))
            }
            for host in hosts {
                if let link = links[host.hostID] {
                    link.name = host.name
                } else {
                    let link = RemoteHostLink(hostID: host.hostID, name: host.name)
                    link.onDisconnected = { [weak self] hostID in self?.connectionEnded(hostID) }
                    links[host.hostID] = link
                }
            }
            for hostID in links.keys where !hosts.contains(where: { $0.hostID == hostID }) {
                links[hostID]?.dropped()
                links[hostID] = nil
            }
            errorMessage = nil
        } catch {
            errorMessage = "Tether couldn't read its paired Macs."
        }
    }

    /// Dials every host that is not revoked, once (reconnect backoff is story 2.3). A refusal marks the host
    /// revoked in the store, so it is not retried until the owner pairs again.
    public func connectAll() async {
        reload()
        await withTaskGroup(of: (String, HostStatus).self) { group in
            for row in rows where row.status != .revoked {
                set(row.id, .connecting)
                let connector = connector
                let host = row.host
                group.addTask { (host.hostID, await connector.connect(host)) }
            }
            for await (hostID, status) in group {
                if status == .revoked {
                    try? directory.markRevoked(hostID, true)
                }
                set(hostID, status)
                if case .connected = status, let connection = await connector.liveConnection(hostID) {
                    links[hostID]?.adopt(connection)
                }
            }
        }
        // Picks up names the hosts' `Welcome` changed; statuses are kept.
        reload()
    }

    /// The app went to the background: AD-5, a backgrounded client holds no connection and does not retry.
    public func disconnectAll() async {
        for row in rows {
            links[row.id]?.dropped()
            await connector.disconnect(row.id)
        }
    }

    /// A live connection ended on its own: the host is offline until the next connect (reconnect is story 2.3).
    private func connectionEnded(_ hostID: String) {
        guard let row = rows.first(where: { $0.id == hostID }), case .connected = row.status else { return }
        set(hostID, .offline)
    }

    /// Settings → Remove (or "Pair again" on the revoked screen): deletes only this host's pin and cache.
    public func remove(_ hostID: String) async {
        links[hostID]?.dropped()
        await connector.disconnect(hostID)
        do {
            try directory.removeHost(hostID)
            errorMessage = nil
        } catch {
            errorMessage = "Tether couldn't remove this Mac."
        }
        reload()
    }

    private func set(_ hostID: String, _ status: HostStatus) {
        guard let index = rows.firstIndex(where: { $0.id == hostID }) else { return }
        rows[index].status = status
    }
}

/// The live connections to paired hosts, one `HostConnection` each (AD-5: one connection per Device↔Host).
public actor RemoteHostConnector: HostConnector {
    private let identity: TLSIdentity
    private let pins: PairedHostStore
    private let appVersion: String
    private let discovery: HostDiscovery?
    private var connections: [String: HostConnection] = [:]

    /// - Parameter discovery: Bonjour services of paired hosts, added to each host's address race.
    public init(identity: TLSIdentity, pins: PairedHostStore, appVersion: String, discovery: HostDiscovery? = nil) {
        self.identity = identity
        self.pins = pins
        self.appVersion = appVersion
        self.discovery = discovery
    }

    public func connect(_ host: PairedHost) async -> HostStatus {
        if let existing = connections[host.hostID], await existing.isConnected,
           let welcome = await existing.welcome {
            return .connected(sessions: welcome.sessions.count)
        }
        guard let pin = try? pins.pin(for: host.hostID) else { return .offline }
        let connection = HostConnection(deviceID: identity.id, appVersion: appVersion)
        do {
            let services = discovery?.endpoint(for: host.hostID).map { [$0] } ?? []
            let welcome = try await connection.connect(to: host, pin: pin, identity: identity, services: services)
            connections[host.hostID] = connection
            // The host's current display name wins over the one stored at pairing (a renamed Mac).
            if let name = welcome.hostName { _ = try? pins.rename(host.hostID, to: name) }
            return .connected(sessions: welcome.sessions.count)
        } catch .refusedByHost {
            return .revoked
        } catch {
            return .offline
        }
    }

    public func disconnect(_ hostID: String) async {
        await connections.removeValue(forKey: hostID)?.disconnect()
    }

    public func liveConnection(_ hostID: String) async -> HostConnection? {
        guard let connection = connections[hostID], await connection.isConnected else { return nil }
        return connection
    }
}

/// Settings → Security → "Require Face ID to open Tether" (off by default; epic Assumption). When on, a cover hides
/// every session until authentication succeeds each time the app comes to the foreground; connections keep running
/// behind it.
@MainActor @Observable
public final class AppLockModel {
    public static let settingTitle = "Require Face ID to open Tether"
    public static let defaultsKey = "requireFaceID"

    public var requireFaceID: Bool {
        didSet {
            defaults.set(requireFaceID, forKey: Self.defaultsKey)
            if !requireFaceID { locked = false }
        }
    }

    /// Content is hidden.
    public private(set) var locked: Bool
    private var authenticating = false

    private let defaults: UserDefaults
    private let authenticate: @MainActor () async -> Bool

    public init(defaults: UserDefaults, authenticate: @escaping @MainActor () async -> Bool) {
        self.defaults = defaults
        self.authenticate = authenticate
        let required = defaults.bool(forKey: Self.defaultsKey)
        requireFaceID = required
        locked = required
    }

    /// Leaving the foreground: lock again.
    public func didEnterBackground() {
        if requireFaceID { locked = true }
    }

    /// Back in the foreground: ask for Face ID while locked.
    public func didBecomeActive() async {
        guard requireFaceID, locked, !authenticating else { return }
        authenticating = true
        defer { authenticating = false }
        if await authenticate() {
            locked = false
        }
    }
}
