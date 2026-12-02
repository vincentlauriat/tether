import AVFoundation
import LocalAuthentication
import Observation
import os
import SwiftUI
import TetherClient
import TetherTransport
import TetherUI
import UIKit

/// The app's state: the device identity, the paired hosts, the pairing flow and the Face ID gate.
@MainActor @Observable
final class AppModel {
    /// Set when the device identity could not be read or created (the Keychain refused): nothing else works.
    let startupError: String?
    let deviceID: String
    let pairing: DevicePairingModel?
    let hosts: PairedHostsModel?
    let lock: AppLockModel
    /// Bonjour services of paired Macs (foreground only, AD-5).
    let discovery: HostDiscovery
    /// Network path changes trigger an immediate resume (foreground only, AD-5).
    let pathWatcher = NetworkPathWatcher()
    /// The open terminal's last screen, read at launch (the app was killed while a terminal was open, AC7).
    private(set) var cachedScreen: TerminalScreenCache?
    let cacheURL = TerminalScreenCache.defaultURL()
    /// Each host's last session list, for the cockpit while it connects or is offline (App Group container).
    let sessionCacheURL = HostSessionCache.defaultURL(directory: PairedHostStore.defaultDirectory())
    private let logger = Logger(subsystem: "fr.lauriat.tether", category: "app")
    /// The pairing flow is on screen as a sheet (Settings → Add Mac, or Pair again).
    var isAddingHost = false
    /// A session to open in the first window that sees it (relaunch restore, the DEBUG terminal script); each window
    /// then keeps its own selection (story 2.6).
    var openRequest: SessionRoute?
    /// An approval to show in the first window that sees it (a tapped alert, E03 story 4).
    var approvalRequest: ApprovalRoute?
    /// Notifications: permission, APNs token, taps (E03 story 4).
    let push = PushCoordinator.shared
    /// Settings → Terminal → Option as Meta (on by default), applied to every open terminal.
    var optionAsMeta: Bool = TerminalOptionAsMetaPreference().isOn {
        didSet { TerminalOptionAsMetaPreference().isOn = optionAsMeta }
    }
    #if DEBUG
    /// The terminal e2e's script (DEBUG builds only; see `DebugTerminal`).
    var debugScript: DebugTerminal.Script?
    #endif

    /// "iPhone" or "iPad", for "This {device} was removed from {host}."
    let deviceKind = UIDevice.current.model

    init(identity: Result<TLSIdentity, TLSIdentityError>, store: PairedHostStore, defaults: UserDefaults) {
        let discovery = HostDiscovery()
        self.discovery = discovery
        lock = AppLockModel(defaults: defaults, authenticate: { await AppModel.authenticateOwner() })
        switch identity {
        case .success(let identity):
            startupError = nil
            deviceID = identity.id
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            let service = DevicePairing(identity: identity, store: store, deviceName: UIDevice.current.name)
            let pairing = DevicePairingModel(service: service, camera: SystemCamera())
            let hosts = PairedHostsModel(directory: store,
                                         connector: RemoteHostConnector(identity: identity, pins: store,
                                                                        appVersion: version, discovery: discovery),
                                         metrics: ClientMetrics(url: ClientMetrics.defaultURL()))
            self.pairing = pairing
            self.hosts = hosts
            // The new host joins the list on "Continue" (`finishPairing`), so "Paired with {host}" stays on screen.
            hosts.reload()
            hosts.announce = { text in UIAccessibility.post(notification: .announcement, argument: text) }
            let sessionCache = HostSessionCache.load(from: sessionCacheURL)
            for (hostID, entry) in sessionCache.hosts {
                hosts.link(hostID)?.seed(sessions: entry.sessions, seenAt: entry.seenDate)
            }
            restoreTerminal(hosts: hosts)
            // Before the first scene: a tap that launched the app reaches the delegate set here.
            push.start(app: self)
        case .failure:
            startupError = "Tether couldn't create its identity in the Keychain on this device."
            deviceID = ""
            pairing = nil
            hosts = nil
        }
    }

    /// The real stores: the device key and host pins in the Keychain, the host cache in the App Group container.
    static func live() -> AppModel {
        let identity = Result { () throws(TLSIdentityError) -> TLSIdentity in
            try DeviceIdentity.loadOrCreate(store: KeychainSecretStore(service: KeychainSecretStore.identityService))
        }
        let store = PairedHostStore(secrets: KeychainSecretStore(service: KeychainSecretStore.hostPinService),
                                    directory: PairedHostStore.defaultDirectory())
        let defaults = UserDefaults(suiteName: PairedHostStore.appGroup) ?? .standard
        return AppModel(identity: identity, store: store, defaults: defaults)
    }

    /// Back in the foreground: Face ID first if required (connections run behind the cover), then resume every host
    /// (story 2.3): each dials at once, then with backoff, and a network path change resumes again.
    func becameActive() async {
        pendingClose?.cancel()
        pendingClose = nil
        if let hosts {
            discovery.start(paired: Set(hosts.rows.filter { $0.status != .revoked }.map(\.id)))
            if !hosts.isForeground {
                hosts.enterForeground()
                pathWatcher.start { [weak hosts] _ in hosts?.networkChanged() }
            }
        }
        await lock.didBecomeActive()
        await push.refreshPermission()
    }

    /// Leaving the foreground starts with `inactive`; `background` can follow seconds later (the simulator showed
    /// 8 s), and the host must see the device gone promptly (E03.4 push window). So the links close once the app has
    /// stayed inactive for `inactiveGrace` (0.5 s) — not while the Face ID sheet is up, and not if it comes straight back
    /// (Control Center, a banner pulled down).
    func resignedActive() {
        guard !lock.authenticating, hosts?.isForeground == true else { return }
        pendingClose?.cancel()
        // Just after a fold or a hinge change the scene may pass through `inactive` while it moves to the other
        // display (story 2.7): the links wait longer then, so a fold never re-dials. Background still closes at once.
        let grace = lastDisplayTransition.map { ContinuousClock.now - $0 < Self.transitionWindow } == true
            ? Self.transitionGrace : Self.inactiveGrace
        pendingClose = Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self else { return }
            await self.closeLinks()
        }
    }

    static let inactiveGrace: Duration = .milliseconds(500)
    static let transitionGrace: Duration = .seconds(3)
    static let transitionWindow: Duration = .seconds(2)
    @ObservationIgnored private var lastDisplayTransition: ContinuousClock.Instant?

    /// A window changed layout or the hinge moved (story 2.7).
    func noteDisplayTransition() {
        lastDisplayTransition = .now
    }
    @ObservationIgnored private var pendingClose: Task<Void, Never>?

    /// AD-5: a backgrounded client holds no connection and does not reconnect. The links close at once, inside a
    /// background task so the close reaches the host before iOS suspends the app (the host then sees the device
    /// unreachable and pushes approvals). The open terminal's screen is kept for a relaunch.
    func enteredBackground() async {
        lock.didEnterBackground()
        pendingClose?.cancel()
        pendingClose = nil
        await closeLinks()
    }

    private func closeLinks() async {
        guard let hosts, hosts.isForeground else { return }
        pathWatcher.stop()
        discovery.stop()
        await hosts.enterBackground()
        // After the close: the cache holds the screen as it stands once nothing more arrives.
        saveOpenTerminal()
        saveSessionCache(hosts)
        logger.notice("left the foreground: every link closed")
    }

    /// Every host's last sessions and when they were true, for the next launch's cockpit.
    private func saveSessionCache(_ hosts: PairedHostsModel) {
        var cache = HostSessionCache.load(from: sessionCacheURL)
        for (hostID, link) in hosts.links {
            if let snapshot = link.cacheSnapshot { cache.record(hostID, sessions: snapshot.sessions, seenAt: snapshot.seenAt) }
        }
        cache.retain(Set(hosts.rows.map(\.id)))
        do {
            try cache.save(to: sessionCacheURL)
        } catch {
            logger.error("could not save the session cache")
        }
    }

    /// The terminal on display, if any, is cached for a relaunch; none open clears the cache.
    private func saveOpenTerminal() {
        guard let hosts else { return }
        for (hostID, link) in hosts.links {
            if let record = link.openTerminals.first?.cacheRecord(hostID: hostID) {
                record.save(to: cacheURL)
                return
            }
        }
        TerminalScreenCache.clear(at: cacheURL)
    }

    /// Launch after the app was killed with a terminal open: reopen it on its cached screen.
    private func restoreTerminal(hosts: PairedHostsModel) {
        guard let cache = TerminalScreenCache.load(from: cacheURL),
              hosts.rows.contains(where: { $0.id == cache.hostID && $0.status != .revoked }) else {
            TerminalScreenCache.clear(at: cacheURL)
            return
        }
        cachedScreen = cache
        openRequest = SessionRoute(hostID: cache.hostID, session: cache.session)
    }

    /// A tapped alert (E03 story 4 AC6): an approval opens its card, which shows the result if it was answered
    /// meanwhile; an input or error alert opens its session once the host lists it.
    func openFromNotification(_ route: PushRoute) {
        guard let hosts, hosts.rows.contains(where: { $0.id == route.hostID }) else { return }
        if let request = route.requestID {
            // A cold launch: the sheet goes up once the window has settled and the host is dialled (up to 10 s), so it
            // is not dropped by the launch's own presentation and the card fills in at once.
            Task {
                for _ in 0..<40 where hosts.link(route.hostID)?.isLive != true {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                approvalRequest = ApprovalRoute(hostID: route.hostID, requestID: request)
            }
            return
        }
        Task {
            for _ in 0..<120 {
                if let session = hosts.link(route.hostID)?.session(route.sessionID) {
                    openRequest = SessionRoute(hostID: route.hostID, session: session)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// The cached screen for `route`, once (the terminal takes it when it opens).
    func takeCachedScreen(for route: SessionRoute) -> TerminalScreenCache? {
        guard let cache = cachedScreen, cache.hostID == route.hostID,
              cache.session.sessionID == route.session.sessionID else { return nil }
        cachedScreen = nil
        return cache
    }

    /// The owner left the terminal (Back): nothing to restore on the next launch.
    func terminalClosed() {
        TerminalScreenCache.clear(at: cacheURL)
    }

    /// "Pair again" on the revoked screen: forget that host, then scan a new code.
    func pairAgain(_ host: PairedHost) async {
        await hosts?.remove(host.hostID)
        pairing?.reset()
        // With no host left the full-screen welcome is the pairing flow; otherwise it comes up as a sheet.
        isAddingHost = hosts?.isEmpty == false
    }

    /// The pairing flow finished ("Continue" on "Paired with {host}"): back to the hosts, dialling the new one.
    func finishPairing() async {
        isAddingHost = false
        pairing?.reset()
        await hosts?.connectAll()
        if let hosts, hosts.isForeground { hosts.enterForeground() }
    }

    private static func authenticateOwner() async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open Tether")
        } catch {
            return false
        }
    }
}

/// The camera permission through AVFoundation; the prompt appears only when `request()` runs (on Scan).
struct SystemCamera: CameraAccess {
    func status() -> CameraPermission {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: .authorized
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    func request() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }
}
