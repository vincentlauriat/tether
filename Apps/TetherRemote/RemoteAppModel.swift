import AppKit
import Observation
import os
import TetherClient
import TetherTransport
import TetherUI

/// Tether Remote's state (epic-remote-mac-client story 1): the device identity, the paired hosts, the pairing flow and
/// the selected session. Everything lives in Remote's own storage (`ClientStorage.remote()`), never in tetherd's.
///
/// Launch: the window shows first ("Opening…"), then `load()` reads the device identity from the Keychain off the
/// main thread (a Keychain prompt must never hold the window back), and only then builds the client stack.
///
/// Lifecycle: a Mac app has no background, so the links stay up while the app runs. At launch the hosts are read,
/// the session cache seeds the sidebar, discovery starts and every host is dialled; a network path change or a wake
/// from sleep resumes over the new path at once. Quitting saves the session cache.
@MainActor @Observable
final class RemoteAppModel {
    static let shared = RemoteAppModel(storage: .remote())

    /// Set when the device identity could not be read or created (the Keychain refused): nothing else works.
    private(set) var startupError: String?
    private(set) var pairing: DevicePairingModel?
    private(set) var hosts: PairedHostsModel?
    /// `load()` has finished (successfully or not).
    private(set) var isLoaded = false
    let storage: ClientStorage
    /// The Add Host sheet is up (⌘⇧N, or the empty window's Add Host).
    var isAddingHost = false
    /// The session in the main area.
    var selection: SessionRoute?
    /// The terminal of the selected session.
    let pane = RemotePaneState()

    @ObservationIgnored let discovery = HostDiscovery()
    @ObservationIgnored let pathWatcher = NetworkPathWatcher()
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?
    private let logger = Logger(subsystem: "fr.lauriat.tether.remote", category: "app")

    /// Cheap: touches neither the Keychain nor the network, so the window can show at once.
    init(storage: ClientStorage) {
        self.storage = storage
    }

    /// Reads (or creates) the device identity under Remote's own Keychain service off the main thread, then builds
    /// the pairing flow and the hosts and dials them. Runs once.
    func load() async {
        guard !isLoaded, hosts == nil, startupError == nil else { return }
        let storage = storage
        let identity = await Task.detached(priority: .userInitiated) {
            Result { () throws(TLSIdentityError) -> TLSIdentity in
                try DeviceIdentity.loadOrCreate(store: KeychainSecretStore(service: storage.identityService))
            }
        }.value
        let store = PairedHostStore(secrets: KeychainSecretStore(service: storage.hostPinService),
                                    directory: storage.hostsDirectory)
        configure(identity: identity, store: store)
        isLoaded = true
    }

    private func configure(identity: Result<TLSIdentity, TLSIdentityError>, store: PairedHostStore) {
        switch identity {
        case .success(let identity):
            startupError = nil
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            let deviceName = Host.current().localizedName ?? "Mac"
            let service = DevicePairing(identity: identity, store: store, deviceName: deviceName)
            pairing = DevicePairingModel(service: service, camera: NoCamera())
            let hosts = PairedHostsModel(directory: store,
                                         connector: RemoteHostConnector(identity: identity, pins: store,
                                                                        appVersion: version, discovery: discovery),
                                         metrics: ClientMetrics(url: storage.metricsURL))
            self.hosts = hosts
            start(hosts)
        case .failure:
            startupError = "Tether Remote couldn't create its identity in the Keychain on this Mac."
            pairing = nil
            hosts = nil
        }
    }

    /// Launch: hosts from the store, the last sessions from the cache (greyed until each `Welcome`), discovery before
    /// the first dial (it waits briefly for a Bonjour service), then every host dials and keeps trying with backoff.
    private func start(_ hosts: PairedHostsModel) {
        hosts.reload()
        hosts.seedSessions(from: storage.sessionCacheURL)
        discovery.start(paired: pairedIDs(hosts))
        hosts.enterForeground()
        pathWatcher.start { [weak hosts] _ in hosts?.networkChanged() }
        // The links are dead after a sleep, often without saying so: resume over the current path at once.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak hosts] _ in
            MainActor.assumeIsolated { hosts?.networkChanged() }
        }
    }

    private func pairedIDs(_ hosts: PairedHostsModel) -> Set<String> {
        Set(hosts.rows.filter { $0.status != .revoked }.map(\.id))
    }

    /// ⌘⇧N or Add Host: the pairing sheet, from its start.
    func addHost() {
        guard let pairing else { return }
        pairing.reset()
        isAddingHost = true
    }

    /// Cancel in the sheet.
    func cancelAddHost() {
        pairing?.reset()
        isAddingHost = false
    }

    /// "Continue" on "Paired with {host}": the new host joins the sidebar and is dialled.
    func finishPairing() async {
        isAddingHost = false
        pairing?.reset()
        guard let hosts else { return }
        hosts.reload()
        discovery.start(paired: pairedIDs(hosts))
        await hosts.hostPaired()
    }

    /// Retry in a host's offline capsule.
    func retry(_ hostID: String) {
        hosts?.retry(hostID)
    }

    /// Quitting: every host's last sessions, for the next launch's sidebar.
    func saveSessionCache() {
        guard let hosts else { return }
        do {
            try hosts.saveSessionCache(to: storage.sessionCacheURL)
        } catch {
            logger.error("could not save the session cache")
        }
    }
}

/// A Mac has no pairing camera: the link is pasted (`tetherd pair`, or Copy Pairing Link on a Tether Mac).
private struct NoCamera: CameraAccess {
    func status() -> CameraPermission { .denied }
    func request() async -> Bool { false }
}
