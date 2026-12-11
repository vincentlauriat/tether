import AppKit
import Observation
import os
import TetherClient
import TetherCore
import TetherTransport
import TetherUI
import UserNotifications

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
    /// What needs the owner across the hosts, and what he has read.
    let attention = AttentionModel()
    /// The notification panel (inspector), ⌘⇧I or the toolbar bell.
    var isPanelShown = false
    /// The host New Session is open for (the sidebar's +, or ⌘N).
    var newSessionHostID: String?

    @ObservationIgnored private var notificationsAuthorized = false
    /// A clicked notification whose session is not listed yet (the app was launched by the click, or the host has
    /// not sent its `Welcome`): selected as soon as it is.
    @ObservationIgnored private var pendingOpen: (hostID: String, sessionID: WireID)?
    @ObservationIgnored private var inputMonitor: Any?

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
            followAttention()
            watchInput()
            requestNotificationPermission()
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

    // MARK: - Attention

    /// The links in sidebar order.
    private var orderedLinks: [RemoteHostLink] {
        guard let hosts else { return [] }
        return hosts.rows.compactMap { hosts.links[$0.id] }
    }

    /// Recomputes `attention` now, then again after any change to what it read (hosts, sessions, approval cards).
    private func followAttention() {
        let fresh = withObservationTracking {
            attention.update(links: orderedLinks, now: Date())
        } onChange: { [weak self] in
            // Fires before the change lands: recompute on the next turn, once it has.
            Task { @MainActor [weak self] in self?.followAttention() }
        }
        notify(fresh)
        openPending()
    }

    /// Selects `route` (sidebar, panel, ⌘⇧U, a notification): the session is read.
    func select(_ route: SessionRoute?) {
        selection = route
        markShownRead()
    }

    /// The owner works on the shown session: its mark and ring clear.
    func markShownRead() {
        guard let selection else { return }
        attention.markRead(hostID: selection.hostID, sessionID: selection.session.sessionID)
    }

    /// ⌘⇧U: the most recent unread item's session.
    func jumpToMostRecentUnread() {
        guard let route = attention.mostRecentUnread?.route else { return }
        select(route)
    }

    var canJumpToUnread: Bool { attention.mostRecentUnread?.route != nil }

    /// A key or a click in the shown terminal reads it (a click elsewhere, such as another tab, does not).
    private func watchInput() {
        guard inputMonitor == nil else { return }
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { event in
            MainActor.assumeIsolated {
                RemoteAppModel.shared.noteInput(event)
            }
            return event
        }
    }

    private func noteInput(_ event: NSEvent) {
        guard selection != nil, let window = event.window, let surface = pane.model?.surface,
              surface.hostView.window === window else { return }
        let inPane: Bool
        if event.type == .keyDown {
            inPane = window.firstResponder === surface.view
        } else {
            let pane = surface.hostView
            inPane = pane.bounds.contains(pane.convert(event.locationInWindow, from: nil))
        }
        if inPane { markShownRead() }
    }

    // MARK: - Notifications

    /// Asked once, after load. Denied: nothing is posted (the marks and the panel still work).
    private func requestNotificationPermission() {
        Task { @MainActor [weak self] in
            let granted = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])) ?? false
            self?.notificationsAuthorized = granted
        }
    }

    /// One local notification per new unread item, only while the app is not active. It names the agent, the session
    /// and the host, never the request.
    private func notify(_ items: [AttentionModel.Item]) {
        guard !items.isEmpty, notificationsAuthorized, !NSApp.isActive else { return }
        for item in items {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.detail
            content.sound = .default
            content.userInfo = ["hostID": item.hostID, "sessionID": item.sessionID.string]
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: item.key, content: content,
                                                                         trigger: nil))
        }
    }

    /// A notification was clicked: bring the window forward on its session, if the host still lists it.
    func openNotification(hostID: String, sessionID: String) {
        NSApp.activate()
        guard let id = WireID(string: sessionID) else { return }
        pendingOpen = (hostID, id)
        openPending()
    }

    private func openPending() {
        guard let pending = pendingOpen, let session = hosts?.link(pending.hostID)?.session(pending.sessionID) else {
            return
        }
        pendingOpen = nil
        select(SessionRoute(hostID: pending.hostID, session: session))
    }

    // MARK: - Session commands

    /// The host ⌘N starts a session on: the shown session's host when it can, else the first that can.
    var newSessionTarget: RemoteHostLink? {
        if let selection, let link = hosts?.link(selection.hostID), link.canCreateSessions { return link }
        return orderedLinks.first { $0.canCreateSessions }
    }

    func newSession(on hostID: String? = nil) {
        guard let link = hostID.flatMap({ hosts?.link($0) }) ?? newSessionTarget, link.canCreateSessions else { return }
        newSessionHostID = link.hostID
    }

    /// After Restart or Delete: a restarted shown session is followed; a deleted shown session is cleared.
    func apply(_ outcome: SessionCommand.Outcome, to command: SessionCommand, hostID: String) {
        let wasShown = selection?.hostID == hostID && selection?.session.sessionID == command.session.sessionID
        guard wasShown else { return }
        switch outcome {
        case .restarted(let fresh): select(SessionRoute(hostID: hostID, session: fresh))
        case .deleted: selection = nil
        case .gone, .failed: break
        }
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
