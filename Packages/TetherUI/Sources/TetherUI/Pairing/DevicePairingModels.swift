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
        "Tether needs the camera to scan the pairing code your Mac shows. Turn on Camera for Tether in Settings, "
        + "or paste the pairing link instead."
    /// UXQ-3 fallback: the Mac's Copy Pairing Link reaches the device through Universal Clipboard.
    public static let pasteHint = "Can't scan? Click Copy Pairing Link on your Mac, then paste it here."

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
        // A pasted link may carry spaces or a line break picked up on the way (Notes, Messages).
        let uri = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let host = try await service.pairDevice(uri: uri)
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
    /// Background: close every link and discard dials in flight.
    func disconnectAll() async
    /// Remove: close and forget the host's connection.
    func forget(_ hostID: String) async
    /// The connection `connect` left open for `hostID`, for the host's session list and terminal.
    func liveConnection(_ hostID: String) async -> HostConnection?
}

extension HostConnector {
    public func liveConnection(_ hostID: String) async -> HostConnection? { nil }
    public func disconnectAll() async {}
    public func forget(_ hostID: String) async { await disconnect(hostID) }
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
///
/// Reconnect (story 2.3, AD-5): in the foreground each host has a loop that dials at once, then with backoff (0.1 s
/// doubling to 5 s, ±20 %), until the host answers; after `offlineAfter` failed attempts its terminals show "{host}
/// is asleep or offline" while the loop keeps trying. A link lost while visible, a network path change, or Retry
/// start the loop again at once. In the background nothing runs: no connection, no attempt, no timer.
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
    /// The app is in the foreground: reconnect loops may run.
    public private(set) var isForeground = false
    /// VoiceOver announcements of every host's cockpit (a session moving into Needs approval, Waiting for input or
    /// Error), handed to each link.
    @ObservationIgnored public var announce: (@MainActor (String) -> Void)? {
        didSet { for link in links.values { link.announce = announce } }
    }
    /// This device's APNs token (E03 story 4): every link sends it after each `Welcome` (`PushRegister`).
    @ObservationIgnored public var pushRegistration: PushRegister? {
        didSet { for link in links.values { link.pushRegistration = pushRegistration } }
    }
    /// A host's link went live (a `Welcome`), with its host id.
    @ObservationIgnored public var onLinkLive: (@MainActor (String) -> Void)? {
        didSet { for link in links.values { link.onLive = onLinkLive } }
    }

    /// Failed attempts after which the host shows as asleep or offline.
    public static let offlineAfter = 2

    private let directory: any PairedHostDirectory
    private let connector: any HostConnector
    private let backoff: ReconnectBackoff
    private let metrics: ClientMetrics?
    private var loops: [String: Task<Void, Never>] = [:]

    public init(directory: any PairedHostDirectory, connector: any HostConnector,
                backoff: ReconnectBackoff = ReconnectBackoff(), metrics: ClientMetrics? = nil) {
        self.directory = directory
        self.connector = connector
        self.backoff = backoff
        self.metrics = metrics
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
                    let link = RemoteHostLink(hostID: host.hostID, name: host.name, metrics: metrics)
                    link.onDisconnected = { [weak self] hostID in self?.connectionEnded(hostID) }
                    link.announce = announce
                    link.pushRegistration = pushRegistration
                    link.onLive = onLinkLive
                    links[host.hostID] = link
                }
            }
            for hostID in links.keys where !hosts.contains(where: { $0.hostID == hostID }) {
                links[hostID]?.dropped()
                links[hostID] = nil
                loops.removeValue(forKey: hostID)?.cancel()
            }
            errorMessage = nil
        } catch {
            errorMessage = "Tether couldn't read its paired Macs."
        }
    }

    /// Dials every host that is not revoked, once each, and waits for the outcomes (pairing done, tests). A refusal
    /// marks the host revoked in the store, so it is not retried until the owner pairs again.
    public func connectAll() async {
        reload()
        await withTaskGroup(of: (String, HostStatus).self) { group in
            for row in rows where row.status != .revoked {
                if row.status != .offline { set(row.id, .connecting) }
                let connector = connector
                let host = row.host
                group.addTask { (host.hostID, await connector.connect(host)) }
            }
            for await (hostID, status) in group {
                await apply(status, to: hostID)
            }
        }
        // Picks up names the hosts' `Welcome` changed; statuses are kept.
        reload()
    }

    /// Back in the foreground: every host's loop dials at once.
    public func enterForeground() {
        isForeground = true
        reload()
        for row in rows where row.status != .revoked {
            links[row.id]?.beginResume(.foreground)
            restartLoop(row.id)
        }
    }

    /// The app went to the background: AD-5, a backgrounded client holds no connection and does not retry. Loops end,
    /// dials in flight are discarded, every link closes (the host sees the device gone and pushes instead).
    public func enterBackground() async {
        isForeground = false
        for (_, loop) in loops { loop.cancel() }
        loops.removeAll()
        for link in links.values { link.dropped() }
        await connector.disconnectAll()
    }

    /// Kept for callers of story 2.2: same as `enterBackground()`.
    public func disconnectAll() async {
        await enterBackground()
    }

    /// The network path changed while visible (Wi-Fi ↔ cellular, VPN): resume over the new path at once.
    public func networkChanged() {
        guard isForeground else { return }
        for row in rows where row.status != .revoked {
            links[row.id]?.beginResume(.network)
            if case .connected = row.status {
                // The old path may be dead without saying so: drop it; the `.disconnected` restarts the loop.
                let connector = connector
                let hostID = row.id
                Task { await connector.disconnect(hostID) }
            } else {
                restartLoop(row.id)
            }
        }
    }

    /// Retry in the offline capsule: dial now.
    public func retry(_ hostID: String) {
        guard isForeground else { return }
        links[hostID]?.setUnreachable(false)
        restartLoop(hostID)
    }

    private func restartLoop(_ hostID: String) {
        loops[hostID]?.cancel()
        loops[hostID] = Task { [weak self] in await self?.maintain(hostID) }
    }

    /// One host's foreground loop: dial until it answers (or refuses this device).
    private func maintain(_ hostID: String) async {
        var attempt = 0
        while isForeground, !Task.isCancelled {
            guard let row = rows.first(where: { $0.id == hostID }), row.status != .revoked else { return }
            if attempt > 0 {
                try? await Task.sleep(for: backoff.delay(beforeAttempt: attempt))
                guard isForeground, !Task.isCancelled else { return }
            }
            if case .connected = row.status {} else if row.status != .offline { set(hostID, .connecting) }
            // The stored host, not the row: a `Welcome` since the last dial may have refreshed its addresses.
            let host = (try? directory.pairedHosts())?.first { $0.hostID == hostID } ?? row.host
            let status = await connector.connect(host)
            guard isForeground, !Task.isCancelled else { return }
            switch status {
            case .connected, .revoked:
                await apply(status, to: hostID)
                return
            case .offline, .connecting:
                attempt += 1
                if attempt >= Self.offlineAfter {
                    set(hostID, .offline)
                    links[hostID]?.setUnreachable(true)
                }
            }
        }
    }

    private func apply(_ status: HostStatus, to hostID: String) async {
        if status == .revoked {
            try? directory.markRevoked(hostID, true)
        }
        set(hostID, status)
        if case .connected = status, let connection = await connector.liveConnection(hostID) {
            links[hostID]?.adopt(connection)
            links[hostID]?.setUnreachable(false)
        }
    }

    /// A live connection ended on its own: in the foreground, resume at once; otherwise wait for the foreground.
    private func connectionEnded(_ hostID: String) {
        guard let row = rows.first(where: { $0.id == hostID }), case .connected = row.status else { return }
        guard isForeground else {
            // Closed for the background: dialled again on the foreground.
            set(hostID, .connecting)
            return
        }
        set(hostID, .connecting)
        links[hostID]?.beginResume(.linkLost)
        restartLoop(hostID)
    }

    /// Settings → Remove (or "Pair again" on the revoked screen): deletes only this host's pin and cache.
    public func remove(_ hostID: String) async {
        loops.removeValue(forKey: hostID)?.cancel()
        links[hostID]?.dropped()
        await connector.forget(hostID)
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

/// The live connections to paired hosts, one `HostConnection` each (AD-5: one connection per Device↔Host), kept for
/// the app's lifetime so a redial is a resume (`reconnect()`: `Hello.resume`, unacked input resent, TSP §8).
///
/// - One dial per host at a time: a second `connect` while one is in flight waits for the same outcome.
/// - `disconnectAll()` (background) bumps an epoch and cancels dials in flight; a dial that completes anyway is
///   closed, never kept (AD-5: a backgrounded client holds no connection).
public actor RemoteHostConnector: HostConnector {
    private let identity: TLSIdentity
    private let pins: PairedHostStore
    private let appVersion: String
    private let discovery: HostDiscovery?
    private let liveness: HostConnection.Liveness
    private var connections: [String: HostConnection] = [:]
    private var inFlight: [String: (id: UInt64, task: Task<HostStatus, Never>)] = [:]
    private var epoch: UInt64 = 0
    private var dialCounter: UInt64 = 0

    /// How long the first connect after a browse starts waits for the host's Bonjour service. Short: it is paid on
    /// every foreground resume of a host with no LAN service (Tailscale only); a service found later joins the next
    /// attempt of the reconnect loop.
    public static let bonjourSettle: Duration = .milliseconds(200)

    /// - Parameter discovery: Bonjour services of paired hosts, added to each host's address race.
    public init(identity: TLSIdentity, pins: PairedHostStore, appVersion: String, discovery: HostDiscovery? = nil,
                liveness: HostConnection.Liveness = .standard) {
        self.identity = identity
        self.pins = pins
        self.appVersion = appVersion
        self.discovery = discovery
        self.liveness = liveness
    }

    public func connect(_ host: PairedHost) async -> HostStatus {
        if let pending = inFlight[host.hostID] {
            return await pending.task.value
        }
        dialCounter += 1
        let id = dialCounter
        let epoch = epoch
        let task = Task { await self.dial(host, epoch: epoch) }
        inFlight[host.hostID] = (id, task)
        let status = await task.value
        if inFlight[host.hostID]?.id == id { inFlight[host.hostID] = nil }
        return status
    }

    private func dial(_ host: PairedHost, epoch: UInt64) async -> HostStatus {
        let connection = connections[host.hostID]
            ?? HostConnection(deviceID: identity.id, appVersion: appVersion, liveness: liveness)
        connections[host.hostID] = connection
        if await connection.isConnected, let welcome = await connection.welcome {
            return .connected(sessions: welcome.sessions.count)
        }
        guard let pin = try? pins.pin(for: host.hostID) else { return .offline }
        let services = await discovery?.endpoints(for: host.hostID, settle: Self.bonjourSettle) ?? []
        let status: HostStatus
        do {
            let welcome: Welcome
            if await connection.hasEndpoint {
                welcome = try await connection.reconnect(host: host, services: services)
            } else {
                welcome = try await connection.connect(to: host, pin: pin, identity: identity, services: services,
                                                       evAck: await connection.eventAck)
            }
            // The host's current display name wins over the one stored at pairing (a renamed Mac).
            if let name = welcome.hostName { _ = try? pins.rename(host.hostID, to: name) }
            // And its current addresses, so a Mac that changed network stays reachable.
            if let addresses = welcome.hostAddresses { _ = try? pins.refreshAddresses(host.hostID, current: addresses) }
            status = .connected(sessions: welcome.sessions.count)
        } catch .refusedByHost {
            status = .revoked
        } catch {
            status = .offline
        }
        guard epoch == self.epoch, !Task.isCancelled else {
            // Backgrounded while dialling: never keep this connection.
            await connection.disconnect()
            return .offline
        }
        return status
    }

    public func disconnect(_ hostID: String) async {
        inFlight[hostID]?.task.cancel()
        await connections[hostID]?.disconnect()
    }

    /// The app went to the background: dials in flight are cancelled and discarded, every link closes.
    public func disconnectAll() async {
        epoch += 1
        for (_, pending) in inFlight { pending.task.cancel() }
        for connection in connections.values { await connection.disconnect() }
    }

    /// Settings → Remove: the host's connection and its session state are forgotten.
    public func forget(_ hostID: String) async {
        await disconnect(hostID)
        connections[hostID] = nil
    }

    public func liveConnection(_ hostID: String) async -> HostConnection? {
        guard let connection = connections[hostID], await connection.isConnected else { return nil }
        return connection
    }

    public func connection(_ hostID: String) async -> HostConnection? {
        connections[hostID]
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
    /// The Face ID sheet is up (the app is briefly inactive behind it).
    public private(set) var authenticating = false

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
