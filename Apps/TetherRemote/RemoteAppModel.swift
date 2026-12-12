import AppKit
import Observation
import os
import TetherClient
import TetherCore
import TetherTransport
import TetherUI
import UserNotifications

/// Tether Remote's state (epic-remote-mac-client stories 1-3): the device identity, the paired hosts, the pairing flow,
/// and the windows with their panes (`PaneWorkspace`, saved to `layout.json`). Everything lives in Remote's own storage
/// (`ClientStorage.remote()`), never in tetherd's.
///
/// Launch: the window shows first ("Opening…"), then `load()` reads the device identity from the Keychain off the
/// main thread (a Keychain prompt must never hold the window back), and only then builds the client stack.
///
/// Lifecycle: a Mac app has no background, so the links stay up while the app runs. At launch the hosts are read,
/// the session cache seeds the sidebar, discovery starts and every host is dialled; a network path change or a wake
/// from sleep resumes over the new path at once. Quitting saves the session cache and the layout.
///
/// Windows and panes (story 3): every window has an id and a pane tree in `workspace`; each pane has its own
/// `RemotePaneState` (`panes`, keyed by pane id). A session shows in one pane at most, across the windows: selecting it
/// anywhere focuses that pane and brings its window forward. A pane's session is gone only when its host is live and
/// does not list it; until then the pane waits. Closing a pane or a window only detaches its terminal.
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
    /// The window the Add Host sheet is up in (⌘⇧N, or the empty window's Add Host).
    var addHostWindowID: UUID?
    /// What needs the owner across the hosts, and what he has read.
    let attention = AttentionModel()
    /// The windows whose notification panel (inspector) is open, ⌘⇧I or the toolbar bell.
    private(set) var panelWindowIDs: Set<UUID> = []
    /// New Session is open for this host, in this window (the sidebar's +, or ⌘T).
    var newSessionRequest: NewSessionRequest?

    struct NewSessionRequest: Equatable {
        var hostID: String
        var windowID: UUID
    }

    /// Every window's panes, saved to `layoutURL` at each change.
    private(set) var workspace: PaneWorkspace
    /// One terminal state per pane, keyed by pane id.
    private(set) var panes: [UUID: RemotePaneState] = [:]
    /// The window that has the keys (the panel, notifications and ⌘⇧U act there).
    private(set) var keyWindowID: UUID?
    let layoutURL: URL

    @ObservationIgnored private var notificationsAuthorized = false
    /// `load()` is under way (it waits on the Keychain off the main thread).
    @ObservationIgnored private var isLoading = false
    /// A clicked notification whose session is not listed yet (the app was launched by the click, or the host has
    /// not sent its `Welcome`): selected as soon as it is.
    @ObservationIgnored private var pendingOpen: (hostID: String, sessionID: WireID)?
    @ObservationIgnored private var inputMonitor: Any?
    /// Windows shown (or being opened) by SwiftUI, by id.
    @ObservationIgnored private var presented: Set<UUID> = []
    /// The saved windows other than the launch window were asked to open (once per launch).
    @ObservationIgnored private var restoredWindows = false
    @ObservationIgnored private var nsWindows: [UUID: WindowRecord] = [:]
    /// The app is quitting: windows closing now keep their layout.
    @ObservationIgnored private(set) var isTerminating = false
    /// Records a Restart or New Session returned, for panes whose host has not listed the session yet: such a pane
    /// waits instead of being pruned.
    @ObservationIgnored private var expected: [PaneSessionKey: SessionInfo] = [:]

    @ObservationIgnored let discovery = HostDiscovery()
    @ObservationIgnored let pathWatcher = NetworkPathWatcher()
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?
    private let logger = Logger(subsystem: "fr.lauriat.tether.remote", category: "app")

    /// Cheap: touches neither the Keychain nor the network, so the window can show at once.
    init(storage: ClientStorage) {
        self.storage = storage
        layoutURL = PaneWorkspace.defaultURL(directory: storage.directory)
        // An unreadable layout opens one empty window.
        workspace = PaneWorkspace.load(from: layoutURL) ?? PaneWorkspace()
    }

    /// Reads (or creates) the device identity under Remote's own Keychain service off the main thread, then builds
    /// the pairing flow and the hosts and dials them. Runs once.
    func load() async {
        // Every window runs this; the windows opened at launch start while the first call waits on the Keychain.
        guard !isLoading, !isLoaded, hosts == nil, startupError == nil else { return }
        isLoading = true
        defer { isLoading = false }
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
            followLayout()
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

    /// ⌘⇧N or Add Host: the pairing sheet, from its start, in `windowID`.
    func addHost(in windowID: UUID?) {
        guard let pairing, let windowID = resolve(windowID) else { return }
        pairing.reset()
        addHostWindowID = windowID
    }

    /// Cancel in the sheet.
    func cancelAddHost() {
        pairing?.reset()
        addHostWindowID = nil
    }

    /// "Continue" on "Paired with {host}": the new host joins the sidebar and is dialled.
    func finishPairing() async {
        addHostWindowID = nil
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

    /// The owner looked at `key`: its mark and ring clear.
    private func markRead(_ key: PaneSessionKey?) {
        guard let key else { return }
        attention.markRead(hostID: key.hostID, sessionID: key.sessionID)
    }

    /// The owner works in window `windowID`'s focused pane: its session is read.
    func markFocusedRead(in windowID: UUID) {
        markRead(workspace.layout(windowID)?.focusedLeaf.session)
    }

    /// ⌘⇧U: the most recent unread item's session, from `windowID`.
    func jumpToMostRecentUnread(in windowID: UUID?) {
        guard let route = attention.mostRecentUnread?.route else { return }
        select(route, in: windowID)
    }

    var canJumpToUnread: Bool { attention.mostRecentUnread?.route != nil }

    /// A key or a click in a pane's terminal reads its session; a click in an unfocused pane focuses it.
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
        guard let window = event.window,
              let windowID = nsWindows.first(where: { $0.value.window === window })?.key,
              let layout = workspace.layout(windowID) else { return }
        for leaf in layout.leaves {
            guard let surface = panes[leaf.id]?.model?.surface, surface.hostView.window === window else { continue }
            if event.type == .keyDown {
                if window.firstResponder === surface.view { markRead(leaf.session) }
            } else {
                let view = surface.hostView
                guard view.bounds.contains(view.convert(event.locationInWindow, from: nil)) else { continue }
                if leaf.id == layout.focusedLeafID {
                    markRead(leaf.session)
                } else {
                    focus(leaf.id, in: windowID)
                }
            }
        }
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

    /// A notification was clicked: bring the key window forward on its session, if the host still lists it.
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
        if let windowID = select(SessionRoute(hostID: pending.hostID, session: session), in: nil) { raise(windowID) }
    }

    // MARK: - Session commands

    /// The host ⌘T starts a session on: the focused pane's host when it can, else the first that can.
    func newSessionTarget(in windowID: UUID?) -> RemoteHostLink? {
        if let windowID = resolve(windowID), let key = workspace.layout(windowID)?.focusedLeaf.session,
           let link = hosts?.link(key.hostID), link.canCreateSessions { return link }
        return orderedLinks.first { $0.canCreateSessions }
    }

    func newSession(on hostID: String? = nil, in windowID: UUID?) {
        guard let windowID = resolve(windowID),
              let link = hostID.flatMap({ hosts?.link($0) }) ?? newSessionTarget(in: windowID),
              link.canCreateSessions else { return }
        newSessionRequest = NewSessionRequest(hostID: link.hostID, windowID: windowID)
    }

    /// The host started the session New Session asked for: it opens in the window's focused pane (even before the
    /// host lists it).
    func opened(_ session: SessionInfo, on hostID: String, in windowID: UUID) {
        expect(session, on: hostID)
        select(SessionRoute(hostID: hostID, session: session), in: windowID)
    }

    /// After Restart or Delete: the pane showing a restarted session follows its new id; a deleted session's pane
    /// goes back to the picker.
    func apply(_ outcome: SessionCommand.Outcome, to command: SessionCommand, hostID: String) {
        let old = PaneSessionKey(hostID: hostID, sessionID: command.session.sessionID)
        switch outcome {
        case .restarted(let fresh):
            expect(fresh, on: hostID)
            changeWorkspace { $0.replace(old, with: PaneSessionKey(hostID: hostID, sessionID: fresh.sessionID)) }
        case .deleted:
            changeWorkspace { $0.replace(old, with: nil) }
        case .gone, .failed:
            break
        }
    }

    private func expect(_ session: SessionInfo, on hostID: String) {
        expected[PaneSessionKey(hostID: hostID, sessionID: session.sessionID)] = session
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

    // MARK: - Windows

    /// The window a command acts on: the one given, else the key window, else the first.
    func resolve(_ windowID: UUID?) -> UUID? {
        if let windowID, workspace.window(windowID) != nil { return windowID }
        if let keyWindowID, workspace.window(keyWindowID) != nil { return keyWindowID }
        return workspace.windows.first?.id
    }

    /// A window appeared showing `id` (`nil`: the window SwiftUI opens at launch, or File → New Window). Returns the id
    /// it shows (a saved window not shown yet, else a new one) and, the first time, the other saved windows to open.
    func claimWindow(_ id: UUID?) -> (id: UUID, others: [UUID]) {
        let claimed: UUID
        if let id {
            claimed = id
            if workspace.window(id) == nil { changeWorkspace { $0.addWindow(id) } }
        } else if let saved = workspace.windows.first(where: { !presented.contains($0.id) }) {
            claimed = saved.id
        } else {
            claimed = changeWorkspace { $0.addWindow() }
        }
        presented.insert(claimed)
        var others: [UUID] = []
        if !restoredWindows {
            restoredWindows = true
            others = workspace.windows.map(\.id).filter { !presented.contains($0) }
            presented.formUnion(others)
        }
        return (claimed, others)
    }

    /// ⌘N: a new window with one empty pane. Returns its id (the caller opens it).
    func newWindow() -> UUID {
        let id = changeWorkspace { $0.addWindow() }
        presented.insert(id)
        return id
    }

    /// The window `id` is on screen as `window`: it is raised by id, keeps its frame under its own name, and reports
    /// becoming key and closing.
    func register(_ window: NSWindow, for id: UUID) {
        if let record = nsWindows[id], record.window === window { return }
        nsWindows[id]?.stopObserving()
        window.setFrameAutosaveName("TetherRemote.\(id.uuidString)")
        let center = NotificationCenter.default
        let key = center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window,
                                     queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowBecameKey(id) }
        }
        let close = center.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                       queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowWillClose(id) }
        }
        nsWindows[id] = WindowRecord(window: window, observers: [key, close])
        if window.isKeyWindow { windowBecameKey(id) }
    }

    private func windowBecameKey(_ id: UUID) {
        keyWindowID = id
    }

    /// The owner closed window `id` (or its last pane): its layout is dropped and its terminals detach, unless it is
    /// the last window (closing it quits: it comes back as it was). While quitting, nothing changes.
    private func windowWillClose(_ id: UUID) {
        nsWindows.removeValue(forKey: id)?.stopObserving()
        presented.remove(id)
        panelWindowIDs.remove(id)
        if keyWindowID == id { keyWindowID = nil }
        guard !isTerminating else { return }
        changeWorkspace { $0.closeWindow(id) }
        // A dropped window's frame is not needed any more (the last window keeps its own).
        if workspace.window(id) == nil { NSWindow.removeFrame(usingName: "TetherRemote.\(id.uuidString)") }
    }

    /// ⌘⇧W.
    func closeWindow(_ windowID: UUID?) {
        guard let windowID = resolve(windowID) else { return }
        nsWindows[windowID]?.window?.performClose(nil)
    }

    private func raise(_ windowID: UUID) {
        nsWindows[windowID]?.window?.makeKeyAndOrderFront(nil)
    }

    /// Quitting (⌘Q, or after the last window closed): from now on a closing window keeps its layout.
    func prepareToTerminate() {
        isTerminating = true
    }

    func saveLayout() {
        do {
            try workspace.save(to: layoutURL)
        } catch {
            logger.error("could not save the layout")
        }
    }

    // MARK: - Panes

    /// The route of window `windowID`'s focused pane (the sidebar's selection there).
    func focusedRoute(in windowID: UUID) -> SessionRoute? {
        guard let leaf = workspace.layout(windowID)?.focusedLeafID else { return nil }
        return panes[leaf]?.route
    }

    /// Selects `route` from window `windowID` (sidebar, panel, ⌘⇧U, a notification): shown in a pane already, that
    /// pane takes the focus and its window comes forward; otherwise it opens in the window's focused pane. The
    /// session is read. Returns the window that shows it.
    @discardableResult
    func select(_ route: SessionRoute?, in windowID: UUID?) -> UUID? {
        guard let route, let windowID = resolve(windowID) else { return nil }
        return place(route, in: windowID, leaf: nil)
    }

    /// The picker of pane `leafID` in window `windowID`: the session opens there (sized to the pane), or focuses the
    /// pane that already shows it.
    func pick(_ route: SessionRoute, leaf leafID: UUID, in windowID: UUID) {
        place(route, in: windowID, leaf: leafID)
    }

    @discardableResult
    private func place(_ route: SessionRoute, in windowID: UUID, leaf leafID: UUID?) -> UUID? {
        let key = PaneSessionKey(hostID: route.hostID, sessionID: route.session.sessionID)
        let placement = changeWorkspace { $0.place(key, in: windowID, leaf: leafID) }
        markRead(key)
        switch placement {
        case .focused(let shownIn, _):
            if shownIn != windowID { raise(shownIn) }
            return shownIn
        case .placed(let placedIn, _, _):
            return placedIn
        case .none:
            return nil
        }
    }

    /// A click in pane `leafID`: it takes the focus, and its session is read.
    func focus(_ leafID: UUID, in windowID: UUID) {
        guard workspace.layout(windowID)?.focusedLeafID != leafID else { return }
        changeWorkspace { $0.update(windowID) { $0.focus(leafID) } }
        markFocusedRead(in: windowID)
    }

    /// ⌘⌥ arrows: the nearest pane in that direction takes the focus; none there, nothing changes.
    func moveFocus(_ direction: PaneDirection, in windowID: UUID?) {
        guard let windowID = resolve(windowID) else { return }
        let moved = changeWorkspace { $0.update(windowID) { $0.moveFocus(direction) } ?? false }
        if moved { markFocusedRead(in: windowID) }
    }

    /// ⌘D / ⌘⇧D: a new empty pane right of / below the focused one, focused, on the picker.
    func split(_ axis: PaneAxis, in windowID: UUID?) {
        guard let windowID = resolve(windowID) else { return }
        changeWorkspace { $0.update(windowID) { _ = $0.split(axis) } }
    }

    /// A divider was dragged and let go.
    func setFraction(_ fraction: Double, split splitID: UUID, in windowID: UUID) {
        changeWorkspace { $0.update(windowID) { $0.setFraction(fraction, split: splitID) } }
    }

    /// ⌘W: the focused pane closes (its sibling takes the space; the session keeps running). The window's only pane
    /// is cleared, then the window closes.
    func closePane(in windowID: UUID?) {
        guard let windowID = resolve(windowID) else { return }
        let result = changeWorkspace { workspace in
            workspace.update(windowID) { $0.close($0.focusedLeafID) }
        }
        if result == .lastPane { nsWindows[windowID]?.window?.performClose(nil) }
    }

    func layoutHasSeveralPanes(_ windowID: UUID) -> Bool {
        (workspace.layout(windowID)?.leaves.count ?? 0) > 1
    }

    // MARK: - Notification panel

    func isPanelShown(in windowID: UUID?) -> Bool {
        guard let windowID = resolve(windowID) else { return false }
        return panelWindowIDs.contains(windowID)
    }

    func setPanel(_ shown: Bool, in windowID: UUID?) {
        guard let windowID = resolve(windowID) else { return }
        if shown { panelWindowIDs.insert(windowID) } else { panelWindowIDs.remove(windowID) }
    }

    // MARK: - Layout upkeep

    /// Changes the workspace, saves it, and brings the panes' terminals in line.
    @discardableResult
    private func changeWorkspace<R>(_ body: (inout PaneWorkspace) -> R) -> R {
        let result = body(&workspace)
        saveLayout()
        syncPanes()
        return result
    }

    /// Prunes gone sessions and syncs the panes now, then again after any change to what decides them (a host going
    /// live, its session list).
    private func followLayout() {
        withObservationTracking {
            guard let hosts else { return }
            for link in hosts.links.values {
                _ = link.isLive
                _ = link.sessions
            }
        } onChange: { [weak self] in
            // Fires before the change lands: act on the next turn, once it has.
            Task { @MainActor [weak self] in self?.followLayout() }
        }
        pruneGone()
        syncPanes()
    }

    /// A pane's session is gone when its host is live and does not list it, or its host is no longer paired; its
    /// pane goes back to the picker. A session a Restart or New Session just returned waits for its listing.
    private func pruneGone() {
        guard let hosts else { return }
        var listed: [String: Set<WireID>] = [:]
        for link in hosts.links.values where link.isLive {
            listed[link.hostID] = Set(link.sessions.map(\.sessionID))
        }
        for key in expected.keys {
            if listed[key.hostID]?.contains(key.sessionID) == true || hosts.link(key.hostID) == nil {
                expected[key] = nil
            } else {
                listed[key.hostID]?.insert(key.sessionID)
            }
        }
        for window in workspace.windows {
            for key in window.layout.leaves.compactMap(\.session) where hosts.link(key.hostID) == nil {
                listed[key.hostID] = []
            }
        }
        var pruned = workspace
        guard !pruned.prune(listed: listed).isEmpty else { return }
        changeWorkspace { $0 = pruned }
    }

    /// One `RemotePaneState` per pane of every window, each showing its pane's session; the states of panes that are
    /// gone close (their terminals detach).
    private func syncPanes() {
        guard let hosts else { return }
        var current = Set<UUID>()
        for leaf in workspace.windows.flatMap(\.layout.leaves) {
            current.insert(leaf.id)
            let pane: RemotePaneState
            if let existing = panes[leaf.id] {
                pane = existing
            } else {
                pane = RemotePaneState()
                panes[leaf.id] = pane
            }
            pane.show(leaf.session, hosts: hosts, hint: leaf.session.flatMap { expected[$0] })
        }
        for (id, pane) in panes where !current.contains(id) {
            pane.close()
            panes[id] = nil
        }
    }
}

/// A window on screen, and its key and close observers.
@MainActor
private struct WindowRecord {
    weak var window: NSWindow?
    let observers: [any NSObjectProtocol]

    func stopObserving() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }
}

/// A Mac has no pairing camera: the link is pasted (`tetherd pair`, or Copy Pairing Link on a Tether Mac).
private struct NoCamera: CameraAccess {
    func status() -> CameraPermission { .denied }
    func request() async -> Bool { false }
}
