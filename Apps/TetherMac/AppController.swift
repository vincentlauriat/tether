import AppKit
import Foundation
import Observation
import TetherClient
import TetherCore
import TetherUI

/// Composition of the Mac app (story 1.6): the daemon registration, the link to tetherd and the menu model.
/// The app holds no session state; tetherd does (AD-3).
@MainActor @Observable
final class AppController {
    static let isHostedByTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// `CFBundleVersion` of this app, compared with `Welcome.host_version` (AD-4).
    static var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    let model = HostMenuModel()
    @ObservationIgnored let options: LaunchOptions
    @ObservationIgnored let daemon: any DaemonControlling
    @ObservationIgnored private(set) var link: HostLink?
    /// Open terminal windows, one per session (story 1.7).
    @ObservationIgnored private(set) lazy var terminals = TerminalWindows(controller: self)
    /// Settings → Devices and the pairing panel (story 1.9); `nil` until the link exists.
    private(set) var devices: DevicesListModel?
    /// Settings → Notifications, iPhone push (E03 story 4); `nil` until the link exists.
    private(set) var pushKey: PushKeyModel?
    @ObservationIgnored private(set) var pairingWindow: PairingWindowController?
    /// argv of the sessions this app started, for Restart (`SessionInfo` carries no argv).
    @ObservationIgnored private var startedArgv: [WireID: [String]] = [:]
    @ObservationIgnored private var openedOnLaunch = false
    /// Set when this app's build differs from the daemon's while sessions run.
    private(set) var pendingUpdate: HostUpdateDecision = .upToDate
    /// The last registration or quit failure, shown in the menu.
    var lastError: String?
    /// The bundled `tetherd` differs from the registered one (a rebuild or update with the same `CFBundleVersion`).
    @ObservationIgnored private var binaryChanged = false
    /// How long a launch with a changed `tetherd` waits for the old daemon before re-registering the new one.
    @ObservationIgnored var rebuiltHostGrace: Duration = .seconds(4)
    /// One silent re-registration per launch at most, so a version that never matches cannot loop.
    @ObservationIgnored private var restartedSilently = false
    /// A restart (unregister → register) is under way: Start host and the silent restart wait for it.
    @ObservationIgnored private var isRestarting = false
    /// SwiftUI's `openWindow`, captured by the menu bar label (always alive) for Dock reopen and launch flags.
    @ObservationIgnored var openWindowAction: (@MainActor (String) -> Void)?
    /// Asks the owner (title, message, action button); tests replace it.
    @ObservationIgnored var confirmer: @MainActor (String, String, String) -> Bool = AppController.runAlert
    /// The launch alert while Claude Code still carries an earlier Tether's hooks; returns whether the owner chose
    /// "Review update…". Tests replace it.
    @ObservationIgnored var hookUpdateAlert: @MainActor () async -> Bool = AppController.runHookUpdateAlert
    /// Writes a string to the pasteboard (Copy cwd); tests replace it.
    @ObservationIgnored var copyToPasteboard: @MainActor (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    /// Sends `SessionKill`; tests replace it.
    @ObservationIgnored lazy var sendKill: @MainActor (WireID) -> Void = { [weak self] id in self?.link?.killSession(id) }
    /// This Mac's name, when the host did not send `host_name`.
    @ObservationIgnored private lazy var localHostName = Host.current().localizedName ?? "this Mac"
    /// The Mac notification for approvals while the cockpit is closed (epic-multi-agent-cockpit story 2).
    let notifier: ApprovalNotifier
    /// Whether the cockpit window is on screen (no notification while it is).
    var cockpitOpen = false
    /// An approval the cockpit should select (a notification click, Review).
    var requestedApproval: WireID?
    /// Settings → Agents: Tether's Claude Code hooks (E03 story 2), through the bundled `tetherd hooks`.
    let hooks: ClaudeHooksModel
    /// Settings → General: open Tether at login.
    let loginItem: LoginItemModel
    /// The Dock icon follows the open windows (the app is `LSUIElement`).
    @ObservationIgnored let dock = DockPresence()
    /// The Settings window's selected tab.
    var settingsTab: SettingsTab = .devices
    /// SwiftUI's `openSettings`, captured by the menu bar label (the DEBUG driver opens Settings with it).
    @ObservationIgnored var openSettingsAction: (@MainActor () -> Void)?
    #if DEBUG
    /// The e2e's approval driver (`-TetherScriptDir`), kept alive for the app's run.
    @ObservationIgnored private var approvalScript: ApprovalScript?
    #endif

    init(daemon: (any DaemonControlling)? = nil, options: LaunchOptions = LaunchOptions(),
         notificationCenter: (any ApprovalNotificationCenter)? = nil, hookRunner: (any HookCommandRunning)? = nil) {
        self.options = options
        self.daemon = daemon ?? (Self.isHostedByTests || !options.manageHost ? InertDaemon() : LaunchAgentDaemon())
        let center = notificationCenter
            ?? (Self.isHostedByTests || !options.notifications ? InertNotificationCenter() : SystemNotificationCenter())
        notifier = ApprovalNotifier(center: center)
        let runner: any HookCommandRunning = if let hookRunner {
            hookRunner
        } else if Self.isHostedByTests {
            UnavailableHookRunner(reason: "The hook installer does not run while tests host the app.")
        } else {
            BundledHookRunner.bundled()
                ?? UnavailableHookRunner(reason: "tetherd is missing from Tether.app. Reinstall Tether.")
        }
        hooks = ClaudeHooksModel(runner: runner, settingsPath: options.hookSettingsPath, port: options.hookPort)
        loginItem = LoginItemModel(item: Self.isHostedByTests || !options.manageHost ? InertLoginItem() : MainAppLoginItem())
        notifier.onOpen = { [weak self] requestID in self?.openApproval(requestID) }
    }

    /// Opens the Settings window on `tab`.
    func openSettings(_ tab: SettingsTab) {
        settingsTab = tab
        NSApp.activate()
        openSettingsAction?()
    }

    /// The host's approvals (`nil` before the link exists).
    var inbox: ApprovalInboxModel? { link?.inbox }

    /// First launch registers the agent; then the link dials the socket and retries while the host is down.
    func launch() {
        guard !Self.isHostedByTests, link == nil else { return }
        dock.start()
        loginItem.registerOnFirstInstalledLaunch()
        if options.manageHost, daemon.registration.registersOnLaunch {
            registerHost()
        } else if options.manageHost {
            checkBundledBinary()
        }
        let link = HostLink(model: model, socketPath: options.socketPath ?? HostLink.defaultSocketPath,
                            appVersion: Self.appBuild, hostName: localHostName) { [weak self] in
            self?.options.manageHost == false ? "Started with -TetherManageHost NO." : self?.daemon.registration.reason
        }
        link.onConnected = { [weak self] model in self?.connected(model) }
        link.onApprovalRaised = { [weak self] card in
            guard let self else { return }
            let open = cockpitOpen
            Task { await self.notifier.approvalRaised(card.card, cockpitOpen: open) }
        }
        link.onApprovalEnded = { [weak self] requestID in self?.notifier.approvalEnded(requestID) }
        if options.openOnLaunch.contains("cockpit") {
            // At once, not on connect: the cockpit also shows the host-down and connecting states.
            openCockpit()
        }
        model.announce = { text in
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        self.link = link
        devices = DevicesListModel(control: HostLinkPairingControl(link: link))
        pushKey = PushKeyModel(control: HostLinkPushKeyControl(link: link))
        link.start()
        Task { await notifier.refresh() }
        // History older than 24 h leaves the Inbox even when no window redraws.
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(600))
                self?.link?.inbox.prune(now: Date())
            }
        }
        #if DEBUG
        if let directory = options.scriptDirectory {
            let script = ApprovalScript(controller: self, directory: directory)
            approvalScript = script
            script.start()
        }
        #endif
        Task { await checkHooksAtLaunch() }
    }

    // MARK: - Claude Code hooks update

    /// Once per launch: while Claude Code's settings still carry an earlier Tether's loopback hooks, an alert offers
    /// the reviewed update (the menu bar panel keeps a row for it). Nothing is written without the diff sheet.
    func checkHooksAtLaunch() async {
        await hooks.refresh()
        guard hooks.needsUpdate, await hookUpdateAlert() else { return }
        reviewHookUpdate()
    }

    /// Settings → Agents with the install diff on screen, for the owner to confirm or cancel.
    func reviewHookUpdate() {
        openSettings(.agents)
        Task { await hooks.reviewUpdate() }
    }

    // MARK: - Approvals (epic-multi-agent-cockpit story 2)

    /// Opens the cockpit on an approval (notification click, Review).
    func openApproval(_ requestID: WireID) {
        requestedApproval = requestID
        openCockpit()
    }

    private func connected(_ model: HostMenuModel) {
        openOnLaunchIfAsked()
        Task { await pushKey?.refresh() }
        let decision = binaryChanged
            ? HostUpdateDecision.decide(hostVersion: "", appVersion: Self.appBuild,
                                        runningSessions: model.runningSessionCount)
            : model.updateDecision(appVersion: Self.appBuild)
        switch decision {
        case .upToDate:
            pendingUpdate = .upToDate
        case .reregisterSilently:
            pendingUpdate = .upToDate
            guard !restartedSilently else { return }
            restartedSilently = true
            Task { await restartHost() }
        case .offerRestart:
            pendingUpdate = decision
        }
    }

    // MARK: - Actions

    /// Start host: registers the agent, or sends the owner to Login Items when approval is pending. Offered only while
    /// no host answers, so an agent macOS still lists as enabled is one launchd dropped (`launchctl bootout`, KeepAlive
    /// given up): `register()` would succeed without loading it, so it is registered afresh. A host that runs but
    /// refuses this app (protocol mismatch, socket deleted) would end too: an accepted trade-off, the owner asked to
    /// start it. A restart already under way ignores the click.
    func registerHost() {
        if daemon.registration == .enabled {
            guard !isRestarting else { return }
            Task { await restartHost() }
            return
        }
        do {
            try daemon.register()
            daemon.recordBundledBinary()
            binaryChanged = false
            lastError = nil
        } catch {
            lastError = "Couldn't start the host: \(error.localizedDescription)"
        }
        if daemon.registration == .requiresApproval {
            daemon.openLoginItemsSettings()
        }
        link?.reconnect()
    }

    /// Launch: a registered agent whose bundled `tetherd` changed is re-registered once the old daemon proves absent
    /// (or, when it answers, through the usual update decision in `connected`).
    func checkBundledBinary() {
        guard daemon.registration == .enabled, daemon.bundledBinaryChanged else { return }
        binaryChanged = true
        Task { [weak self, grace = rebuiltHostGrace] in
            try? await Task.sleep(for: grace)
            await self?.restartIfRebuiltHostIsDown()
        }
    }

    /// A launch with a changed `tetherd` found no running host (launchd refuses the new binary under the old
    /// registration): re-register once, nothing runs that could end.
    func restartIfRebuiltHostIsDown() async {
        guard binaryChanged, !restartedSilently else { return }
        if case .running = model.state { return }
        restartedSilently = true
        await restartHost()
    }

    /// Unregister → register: the new build's tetherd replaces the old one (sessions end, AD-4). An unregister that
    /// fails (the agent launchd already dropped) does not stop the register; one restart runs at a time, and a
    /// re-registration macOS holds for approval sends the owner to Login Items.
    func restartHost() async {
        guard !isRestarting else { return }
        isRestarting = true
        defer { isRestarting = false }
        do {
            try? await daemon.unregister()
            try daemon.register()
            daemon.recordBundledBinary()
            binaryChanged = false
            pendingUpdate = .upToDate
            lastError = nil
        } catch {
            lastError = "Couldn't restart the host: \(error.localizedDescription)"
        }
        if daemon.registration == .requiresApproval {
            daemon.openLoginItemsSettings()
        }
        link?.reconnect()
    }

    /// Quit Host: unregisters the agent so KeepAlive does not bring it back.
    func quitHost() async {
        do {
            try await daemon.unregister()
            lastError = nil
        } catch {
            lastError = "Couldn't quit the host: \(error.localizedDescription)"
        }
        link?.reconnect()
    }

    /// New Session: starts it, then opens its window (R7 AC1).
    func createSession(_ preset: SessionPreset, customCommand: String, directory: URL?) async throws {
        guard let argv = preset.argv(customCommand: customCommand) else { return }
        let session = try await startSession(argv: argv, cwd: directory?.path(percentEncoded: false),
                                             name: preset.sessionName(customCommand: customCommand))
        terminals.open(session)
    }

    @discardableResult
    func startSession(argv: [String], cwd: String?, name: String?) async throws -> SessionInfo {
        guard let link else { throw HostConnectionError.notConnected }
        let session = try await link.createSession(argv: argv, cwd: cwd, name: name)
        startedArgv[session.sessionID] = argv
        return session
    }

    // MARK: - Cockpit (epic-multi-agent-cockpit story 1)

    /// `{host}` in rows and empty states.
    var hostDisplayName: String { model.hostName ?? localHostName }

    func openCockpit() {
        NSApp.activate()
        openWindowAction?("cockpit")
    }

    /// The inspector's Command: the argv this app started the session with, else its title.
    func command(for session: SessionInfo) -> String {
        guard let argv = startedArgv[session.sessionID] else { return session.name ?? "—" }
        if argv.isEmpty { return "Login shell" }
        if argv.count == 3, argv[0] == "/bin/sh", argv[1] == "-c" { return argv[2] }
        return argv.joined(separator: " ")
    }

    func copyWorkingDirectory(of session: SessionInfo) {
        guard let cwd = session.cwd else { return }
        copyToPasteboard(cwd)
    }

    /// Terminate session: asks first, then `SessionKill` (SIGHUP, SIGKILL after 5 s).
    func terminate(_ session: SessionInfo) {
        guard session.state != .exited else { return }
        guard confirmer("Terminate \(session.rowTitle)?",
                        "Its process and everything it started stop. Open terminal windows keep the output.",
                        "Terminate") else { return }
        sendKill(session.sessionID)
    }

    // MARK: - Terminal windows (story 1.7)

    /// Opens the session's window, or brings it to the front.
    func openTerminal(_ session: SessionInfo) {
        NSApp.activate()
        terminals.open(session)
    }

    /// ⌘T: a new shell session in the key window's directory, as a tab of that window.
    func newSessionTab() {
        let anchor = terminals.key
        let cwd = anchor?.model.session.cwd
        Task {
            do {
                let session = try await startSession(argv: SessionPreset.shell.argv() ?? [], cwd: cwd,
                                                     name: SessionPreset.shell.title)
                terminals.open(session, tabbedWith: anchor)
            } catch {
                lastError = "Couldn't start the session: \(error.localizedDescription)"
            }
        }
    }

    /// Restart (exited footer): the same command in the same directory, in the same window position.
    func restart(_ terminal: TerminalWindowController) {
        let old = terminal.model.session
        let argv = startedArgv[old.sessionID] ?? SessionPreset.shell.argv() ?? []
        Task {
            do {
                let session = try await startSession(argv: argv, cwd: old.cwd, name: old.name)
                terminals.open(session, tabbedWith: terminal)
                terminal.close()
            } catch {
                lastError = "Couldn't restart the session: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Pairing (story 1.9)

    /// Pair Device (menu bar, Settings → Devices): the QR panel.
    func openPairing() {
        guard let link else { return }
        NSApp.activate()
        if let pairingWindow {
            pairingWindow.showWindow(nil)
            return
        }
        let panel = PairingPanelModel(control: HostLinkPairingControl(link: link),
                                      clipboard: GeneralPasteboardLinkClipboard())
        panel.onPaired = { [weak self] _ in
            Task { await self?.devices?.reload() }
        }
        let window = PairingWindowController(model: panel)
        window.onClose = { [weak self] in
            self?.pairingWindow = nil
            Task { await self?.devices?.reload() }
        }
        pairingWindow = window
        window.showWindow(nil)
    }

    /// `-TetherOpenOnLaunch sessions,pairing`: opens those windows once connected (screenshots, manual checks).
    private func openOnLaunchIfAsked() {
        guard !openedOnLaunch, !options.openOnLaunch.isEmpty else { return }
        openedOnLaunch = true
        if options.openOnLaunch.contains("sessions") {
            for session in model.sessions where session.state == .running {
                terminals.open(session)
            }
        }
        if options.openOnLaunch.contains("pairing") {
            openPairing()
        }
        if let directory = options.snapshotDirectory {
            let times = options.snapshotTimes
            Task {
                var elapsed = 0.0
                for (index, time) in times.enumerated() {
                    try? await Task.sleep(for: .seconds(max(time - elapsed, 0)))
                    elapsed = time
                    let suffix = index == 0 ? "" : "-\(index + 1)"
                    DevSnapshots.write(to: directory, suffix: suffix)
                    DevSnapshots.writeCockpitOrder(model.lists(at: Date()), menu: model.menuSessions, to: directory,
                                                   suffix: suffix)
                }
            }
        }
    }

    // MARK: - Confirmations

    /// Quit Host confirms when live sessions exist (EXPERIENCE.md#mac); returns whether to go ahead.
    func confirmQuit() -> Bool {
        guard let message = model.quitConfirmation else { return true }
        return confirm(title: "Quit the Tether host?", message: message, action: "Quit Host")
    }

    func confirmRestart() -> Bool {
        guard let title = pendingUpdate.restartTitle else { return true }
        return confirm(title: title + "?", message: "A newer Tether is installed. Restarting the host ends them.",
                       action: "Restart Host")
    }

    private func confirm(title: String, message: String, action: String) -> Bool {
        confirmer(title, message, action)
    }

    /// Runs the alert from a run loop block, not from this task: a modal loop entered inside a main-queue job would
    /// hold the main queue, and every other main-actor task (the link, the menu) would wait for the owner's answer.
    private static func runHookUpdateAlert() async -> Bool {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated {
                    NSApp.activate()
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = ClaudeHooksModel.updateTitle
                    alert.informativeText = ClaudeHooksModel.updateMessage
                    alert.addButton(withTitle: ClaudeHooksModel.updateAction)
                    alert.addButton(withTitle: "Later")
                    continuation.resume(returning: alert.runModal() == .alertFirstButtonReturn)
                }
            }
        }
    }

    private static func runAlert(title: String, message: String, action: String) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Test and development flags, read only from the launch arguments (`UserDefaults`' volatile argument domain),
/// never from persisted defaults: `-TetherSocketPath PATH` dials another tetherd, `-TetherManageHost NO` never
/// registers or unregisters the LaunchAgent, `-TetherOpenOnLaunch sessions,pairing,cockpit` opens those windows,
/// `-TetherSnapshotDir DIR` writes a PNG of each of them (`DevSnapshots`), `-TetherSnapshotAt 3,20` at those
/// seconds after connecting (default 3; later ones get a `-2`, `-3` suffix), `-TetherNotifications off` never asks
/// for or posts notifications, `-TetherScriptDir DIR` (DEBUG) drives the approval cards from command files,
/// `-TetherHookSettingsPath PATH` points Settings → Agents at another Claude Code settings file (the e2e's temp file;
/// the default is the installer's: `$CLAUDE_CONFIG_DIR`, else `~/.claude`), and `-TetherHookPort N` names the port of
/// the earlier loopback-TCP hooks the installer replaces (the e2e seeds such entries).
struct LaunchOptions {
    var socketPath: String?
    var manageHost = true
    var openOnLaunch: Set<String> = []
    var snapshotDirectory: String?
    var snapshotTimes: [Double] = [3]
    /// `-TetherNotifications off`: never ask for or post notifications (e2e runs).
    var notifications = true
    /// `-TetherScriptDir DIR` (DEBUG builds): the e2e's approval driver (`ApprovalScript`).
    var scriptDirectory: String?
    /// `-TetherHookSettingsPath PATH`: the Claude Code settings file Settings → Agents reads and edits.
    var hookSettingsPath: String?
    /// `-TetherHookPort N`: the port of the earlier loopback-TCP hook entries to recognize (installer `--port`; 7342).
    var hookPort: UInt16?

    init(arguments: [String: Any] = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)) {
        socketPath = (arguments["TetherSocketPath"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if let manage = arguments["TetherManageHost"] as? String {
            manageHost = !["NO", "no", "false", "0"].contains(manage)
        }
        snapshotDirectory = arguments["TetherSnapshotDir"] as? String
        scriptDirectory = (arguments["TetherScriptDir"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        hookSettingsPath = (arguments["TetherHookSettingsPath"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        hookPort = (arguments["TetherHookPort"] as? String).flatMap { UInt16($0) }
        if let value = arguments["TetherNotifications"] as? String {
            notifications = !["off", "NO", "no", "false", "0"].contains(value)
        }
        if let times = arguments["TetherSnapshotAt"] as? String {
            let parsed = times.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if !parsed.isEmpty { snapshotTimes = parsed.sorted() }
        }
        if let open = arguments["TetherOpenOnLaunch"] as? String {
            openOnLaunch = Set(open.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        }
    }
}
