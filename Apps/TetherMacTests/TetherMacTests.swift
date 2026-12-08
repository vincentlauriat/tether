import Foundation
import AppKit
import SwiftUI
import Synchronization
import Testing
import TetherCore
import TetherUI
@testable import TetherMac

@Suite struct TetherMacTests {
    @Test func hostAppHasTheMacBundleIdentifier() {
        #expect(Bundle.main.bundleIdentifier == "fr.lauriat.tether.mac")
    }

    @Test func hostAppEmbedsTheDaemon() {
        let daemon = Bundle.main.bundleURL.appending(path: "Contents/MacOS/tetherd")
        #expect(FileManager.default.isExecutableFile(atPath: daemon.path))
    }

    /// AC1, package half: SMAppService.agent(plistName:) finds this plist in Contents/Library/LaunchAgents.
    @Test func hostAppEmbedsTheLaunchAgent() throws {
        let url = Bundle.main.bundleURL
            .appending(path: "Contents/Library/LaunchAgents/\(LaunchAgentDaemon.plistName)")
        let plist = try #require(NSDictionary(contentsOf: url) as? [String: Any])
        #expect(plist["Label"] as? String == "fr.lauriat.tether.daemon")
        #expect(plist["BundleProgram"] as? String == "Contents/MacOS/tetherd")
        #expect(plist["KeepAlive"] as? Bool == true)
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect(plist["AssociatedBundleIdentifiers"] as? [String] == ["fr.lauriat.tether.mac"])
    }

    @Test func launchAgentIsNotCopiedAsAResource() {
        #expect(Bundle.main.url(forResource: "fr.lauriat.tether.daemon", withExtension: "plist") == nil)
    }

    /// Hosted by XCTest, the app never registers the agent or dials the host.
    @MainActor @Test func testsNeverTouchLaunchd() {
        #expect(AppController.isHostedByTests)
        let controller = AppController()
        #expect(controller.daemon is InertDaemon)
        controller.launch()
        #expect(controller.link == nil)
    }

    @Test func everyRegistrationStateHasAReason() {
        #expect(DaemonRegistration.requiresApproval.reason == "Approve Tether in System Settings → General → Login Items.")
        for state in [DaemonRegistration.notRegistered, .enabled, .requiresApproval, .notFound] {
            #expect(state.reason?.isEmpty == false)
        }
    }

    @Test func glyphVariantsAreTemplates() {
        for variant in [TetherUI.MenuBarGlyphVariant.normal, .attention, .notRunning] {
            let image = MenuBarGlyph.image(variant)
            #expect(image.isTemplate)
            #expect(image.size == NSSize(width: 18, height: 18))
        }
    }
}

// MARK: - Story 1.7: terminal windows

@MainActor final class RecordingControl: TerminalSessionControl {
    var calls: [String] = []
    var deviceID: String?
    func attach(_ terminal: TerminalSessionModel) { calls.append("attach") }
    func detach(_ terminal: TerminalSessionModel) { calls.append("detach") }
    func sendInput(_ bytes: [UInt8], to sessionID: WireID) { calls.append("input \(String(decoding: bytes, as: UTF8.self))") }
    func resize(_ sessionID: WireID, columns: Int, rows: Int) { calls.append("resize") }
}

@MainActor final class RecordingActions: TerminalWindowActions {
    var calls: [String] = []
    func newTab(from window: TerminalWindowController) { calls.append("newTab") }
    func restart(_ window: TerminalWindowController) { calls.append("restart") }
    func windowClosed(_ window: TerminalWindowController) { calls.append("closed") }
    func windowKeyChanged(_ window: TerminalWindowController, isKey: Bool) { calls.append("key \(isKey)") }
}

@MainActor @Suite struct TerminalWindowTests {
    let control = RecordingControl()
    let actions = RecordingActions()
    let session = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0,
                              createdAt: 1, name: "Shell", cwd: "/tmp/project")

    private func window() -> TerminalWindowController {
        let model = TerminalSessionModel(session: session, surface: SwiftTermSurface(), control: control)
        return TerminalWindowController(model: model, actions: actions)
    }

    @Test func opensAsANativeTabbableWindowAndAttaches() throws {
        let controller = window()
        let window = try #require(controller.window)
        #expect(window.title == "Shell")
        #expect(window.subtitle == "/tmp/project")
        #expect(window.tabbingMode == .preferred)
        #expect(window.tabbingIdentifier == TerminalWindows.tabbingIdentifier)
        #expect(!window.isRestorable)
        #expect(control.calls == ["attach"])
        #expect(window.firstResponder === controller.model.surface.view, "keys go to the grid")
        controller.close()
    }

    @Test func closingDetachesAndNeverKills() {
        let controller = window()
        controller.showWindow(nil)
        controller.close()
        #expect(control.calls == ["attach", "detach"])
        #expect(actions.calls.contains("closed"))
    }

    @Test func fontAndOptionAsMetaArePerWindow() {
        let controller = window()
        #expect(controller.model.surface.fontSize == 13)
        controller.biggerFont()
        controller.biggerFont()
        controller.smallerFont()
        #expect(controller.model.surface.fontSize == 14)
        #expect(controller.optionAsMeta)
        controller.optionAsMeta = false
        #expect(!controller.model.surface.optionAsMeta)
        let other = window()
        #expect(other.optionAsMeta, "another window keeps its own setting")
        controller.close()
        other.close()
    }

    /// Story 2.5 (AD-8): while the iPhone owns the size the window shows its grid pinned; becoming key sends this
    /// window's size and makes the Mac the owner.
    @Test func focusingTheWindowTakesTheSizeFromThePhone() throws {
        control.deviceID = "local"
        let phoneOwned = SessionInfo(sessionID: session.sessionID, state: .running, cols: 45, rows: 25, outSeq: 0,
                                     createdAt: 1, name: "Shell", sizeOwner: "phone")
        let model = TerminalSessionModel(session: phoneOwned, surface: SwiftTermSurface(), control: control)
        let controller = TerminalWindowController(model: model, actions: actions)
        model.receive(.replay(sessionID: session.sessionID, seq: 0, bytes: Data()))
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        #expect(model.surface.size == (45, 25), "the phone's grid, pinned")
        #expect(!control.calls.contains("resize"), "going live sends no size while the phone owns it")
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(control.calls.last == "resize")
        #expect(model.isSizeOwner && model.surface.pinnedGrid == nil)
        controller.close()
    }

    @Test func newTabAndRestartGoThroughTheApp() {
        let controller = window()
        controller.newWindowForTab(nil)
        #expect(actions.calls == ["newTab"])
        controller.close()
    }

    @Test func canvasFollowsTheAppearance() {
        let controller = window()
        let canvas = controller.window?.contentView
        canvas?.appearance = NSAppearance(named: .darkAqua)
        canvas?.viewDidChangeEffectiveAppearance()
        #expect(controller.model.surface.theme == .night)
        canvas?.appearance = NSAppearance(named: .aqua)
        canvas?.viewDidChangeEffectiveAppearance()
        #expect(controller.model.surface.theme == .day)
        controller.close()
    }
}

@Suite struct LaunchOptionsTests {
    @Test func defaultsManageTheRealHost() {
        let options = LaunchOptions(arguments: [:])
        #expect(options.socketPath == nil)
        #expect(options.manageHost)
        #expect(options.openOnLaunch.isEmpty)
    }

    @Test func testFlagsPointAtAnotherHostAndNeverTouchLaunchd() {
        let options = LaunchOptions(arguments: ["TetherSocketPath": "/tmp/t.sock", "TetherManageHost": "NO",
                                                "TetherOpenOnLaunch": "sessions, pairing"])
        #expect(options.socketPath == "/tmp/t.sock")
        #expect(!options.manageHost)
        #expect(options.openOnLaunch == ["sessions", "pairing"])
    }

    @MainActor @Test func unmanagedHostUsesTheInertDaemon() {
        let controller = AppController(options: LaunchOptions(arguments: ["TetherManageHost": "NO"]))
        #expect(controller.daemon is InertDaemon)
    }

    @Test func hookFlagsPointAgentsAtATempSettingsFile() {
        let options = LaunchOptions(arguments: ["TetherHookSettingsPath": "/tmp/x/settings.json",
                                                "TetherHookPort": "17452"])
        #expect(options.hookSettingsPath == "/tmp/x/settings.json")
        #expect(options.hookPort == 17452)
        #expect(LaunchOptions(arguments: [:]).hookSettingsPath == nil)
    }
}

// MARK: - E03 story 2: Settings → Agents

@MainActor @Suite struct AgentsSettingsTests {
    /// Hosted by XCTest, the row never runs an installer, so the owner's ~/.claude is never read.
    @Test func testsNeverRunTheInstaller() async {
        let controller = AppController()
        await controller.hooks.refresh()
        #expect(controller.hooks.state == .unreadable)
        #expect(controller.hooks.failure?.details == "The hook installer does not run while tests host the app.")
    }

    @Test func theAgentsRowAndDiffSheetRender() {
        let hooks = ClaudeHooksModel(runner: UnavailableHookRunner(reason: "test"))
        let row = NSHostingView(rootView: AgentsSettingsView(hooks: hooks))
        row.frame = NSRect(x: 0, y: 0, width: 520, height: 300)
        row.layoutSubtreeIfNeeded()
        #expect(row.fittingSize.width > 0)
        let proposal = HookChangeProposal(action: .install, settingsPath: "/tmp/s.json", diff: "+a\n-b\n", events: [],
                                          originalSHA256: "00")
        let sheet = NSHostingView(rootView: HookDiffSheet(proposal: proposal, confirm: {}, cancel: {}))
        #expect(sheet.fittingSize == CGSize(width: 640, height: 480))
        let diff = DiffText.attributed("--- a\n+x\n-y\n")
        #expect(String(diff.characters) == "--- a\n+x\n-y\n\n")
    }

    /// The bundled tetherd answers `hooks status --json` on a temp file (the path the row runs).
    @Test func theBundledTetherdAnswersHooksStatus() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "tether-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = folder.appending(path: "settings.json")
        try Data("{}\n".utf8).write(to: settings)
        let runner = try #require(BundledHookRunner.bundled())
        let hooks = ClaudeHooksModel(runner: runner, settingsPath: settings.path(percentEncoded: false), port: 17999)
        await hooks.refresh()
        #expect(hooks.state == .off)
        #expect(hooks.settingsPath == settings.path(percentEncoded: false))
        await hooks.prepare(.install)
        // Command hooks on the hook socket; the port only names earlier entries, none of which are here.
        #expect(hooks.proposal?.diff.contains("http://localhost/v1/claude/permission") == true)
        #expect(hooks.proposal?.diff.contains("127.0.0.1") == false)
        hooks.cancel()
        #expect(try Data(contentsOf: settings) == Data("{}\n".utf8), "nothing written without confirm")
    }
}

// MARK: - epic-multi-agent-cockpit story 1: the cockpit

@MainActor @Suite struct CockpitTests {
    let session = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0,
                              createdAt: 1, name: "Claude Code", cwd: "/work/billing-svc", agentKind: .claudeCode,
                              agentState: .working)

    @Test func terminateAsksBeforeSendingSessionKill() {
        let controller = AppController()
        var asked: [String] = []
        var killed: [WireID] = []
        controller.sendKill = { killed.append($0) }
        controller.confirmer = { title, _, action in
            asked.append("\(title) [\(action)]")
            return false
        }
        controller.terminate(session)
        #expect(asked == ["Terminate Claude Code, billing-svc? [Terminate]"])
        #expect(killed.isEmpty, "declined: nothing is sent")
        controller.confirmer = { _, _, _ in true }
        controller.terminate(session)
        #expect(killed == [session.sessionID])
        var exited = session
        exited.state = .exited
        controller.terminate(exited)
        #expect(killed.count == 1, "an exited session is not killed again")
    }

    @Test func copyCwdWritesThePathThroughTheInjectedPasteboard() {
        let controller = AppController()
        var copied: [String] = []
        controller.copyToPasteboard = { copied.append($0) }
        controller.copyWorkingDirectory(of: session)
        var noCwd = session
        noCwd.cwd = nil
        controller.copyWorkingDirectory(of: noCwd)
        #expect(copied == ["/work/billing-svc"])
    }

    @Test func inspectorCommandFallsBackToTheTitle() {
        let controller = AppController()
        #expect(controller.command(for: session) == "Claude Code")
        #expect(!controller.hostDisplayName.isEmpty)
    }

    @Test func statusColoursResolvePerAppearance() throws {
        let color = NSColor(SessionStatus.Tone.approval.color)  // the shared TetherUI token (story 4.3)
        var light: NSColor?
        var dark: NSColor?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance { light = color.usingColorSpace(.sRGB) }
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance { dark = color.usingColorSpace(.sRGB) }
        let l = try #require(light), d = try #require(dark)
        #expect(Int((l.redComponent * 255).rounded()) == 0xB3 && Int((l.greenComponent * 255).rounded()) == 0x3A)
        #expect(Int((d.redComponent * 255).rounded()) == 0xFF && Int((d.greenComponent * 255).rounded()) == 0x9F)
    }

    @Test func cockpitAndSnapshotLaunchFlags() {
        let options = LaunchOptions(arguments: ["TetherOpenOnLaunch": "cockpit", "TetherSnapshotAt": "20, 3"])
        #expect(options.openOnLaunch == ["cockpit"])
        #expect(options.snapshotTimes == [3, 20])
        #expect(LaunchOptions(arguments: [:]).snapshotTimes == [3])
    }
}

// MARK: - epic-multi-agent-cockpit story 2: approvals on the Mac

/// A notification center that records what the notifier asked of it.
@MainActor final class RecordingNotificationCenter: ApprovalNotificationCenter {
    var onOpen: (@MainActor (String) -> Void)?
    let canAsk = true
    var status: NotificationPermission = .notDetermined
    var grant = true
    var prompts = 0
    var posted: [(id: String, title: String, subtitle: String, body: String)] = []
    var removed: [String] = []

    func permission() async -> NotificationPermission { status }
    func requestPermission() async -> Bool {
        prompts += 1
        status = grant ? .allowed : .denied
        return grant
    }
    func post(id: String, title: String, subtitle: String, body: String) async {
        posted.append((id, title, subtitle, body))
    }
    func remove(id: String) { removed.append(id) }
}

@MainActor @Suite struct ApprovalNotificationTests {
    static func card() -> ApprovalCard {
        ApprovalCard(request: ApprovalRequest(
            requestID: WireID.makeV7(), sessionID: WireID.makeV7(), nonce: Base64URLBytes([1]), tool: "Bash",
            summary: "npm test", createdAt: 1, expiresAt: 2, toolInput: .object(["command": .string("npm test")]),
            sessionName: "Claude Code", cwd: "/work/tether-api", agentKind: .claudeCode),
            deviceID: "local", hostName: "Studio Mac")
    }

    @Test func theFirstApprovalWithTheCockpitClosedAsksThenPostsAndTheClickOpensIt() async {
        let center = RecordingNotificationCenter()
        let notifier = ApprovalNotifier(center: center)
        var opened: [WireID] = []
        notifier.onOpen = { opened.append($0) }
        let card = Self.card()

        await notifier.approvalRaised(card, cockpitOpen: true)
        #expect(center.prompts == 0 && center.posted.isEmpty, "cockpit open: no notification, no prompt")

        await notifier.approvalRaised(card, cockpitOpen: false)
        #expect(center.prompts == 1 && notifier.permission == .allowed)
        #expect(center.posted.map(\.id) == [card.request.requestID.string])
        #expect(center.posted.first?.title == "Claude Code needs approval")
        #expect(center.posted.first?.subtitle == "tether-api on Studio Mac")
        #expect(center.posted.first?.body == "Bash: npm test")
        await notifier.approvalRaised(Self.card(), cockpitOpen: false)
        #expect(center.prompts == 1 && center.posted.count == 2, "asked once")

        center.onOpen?(card.request.requestID.string)
        #expect(opened == [card.request.requestID])
        notifier.approvalEnded(card.request.requestID)
        #expect(center.removed == [card.request.requestID.string])
    }

    @Test func deniedNotificationsPostNothingAndSettingsKnows() async {
        let center = RecordingNotificationCenter()
        center.grant = false
        let notifier = ApprovalNotifier(center: center)
        await notifier.approvalRaised(Self.card(), cockpitOpen: false)
        await notifier.approvalRaised(Self.card(), cockpitOpen: false)
        #expect(center.prompts == 1 && center.posted.isEmpty && notifier.permission == .denied)
    }

    @Test func aNotificationClickOpensTheCockpitOnThatApproval() {
        let center = RecordingNotificationCenter()
        let controller = AppController(notificationCenter: center)
        var opened: [String] = []
        controller.openWindowAction = { opened.append($0) }
        let id = WireID.makeV7()
        center.onOpen?(id.string)
        #expect(controller.requestedApproval == id && opened == ["cockpit"])
    }

    @Test func testsAndTheNotificationsFlagNeverUseTheSystemCenter() {
        #expect(!LaunchOptions(arguments: ["TetherNotifications": "off"]).notifications)
        #expect(LaunchOptions(arguments: [:]).notifications)
        #expect(LaunchOptions(arguments: ["TetherScriptDir": "/tmp/x"]).scriptDirectory == "/tmp/x")
    }
}

@MainActor @Suite struct ApprovalCardLayoutTests {
    /// A long request scrolls inside the card (EXPERIENCE.md: never cut off, long requests scroll in the card): the
    /// card's height stays bounded by `requestMaxHeight` instead of growing with the input.
    @Test func aLongRequestScrollsInsideABoundedCard() {
        let long = (1...300).map { "line \($0) of a very long generated script" }.joined(separator: "\n")
        func height(_ text: String) -> CGFloat {
            let request = ApprovalRequest(requestID: WireID.makeV7(), sessionID: WireID.makeV7(),
                                          nonce: Base64URLBytes([1]), tool: "Bash", summary: "sh script", createdAt: 1,
                                          expiresAt: 2, toolInput: .string(text), sessionName: "api", cwd: "/p",
                                          agentKind: .claudeCode)
            let model = ApprovalCardModel(card: ApprovalCard(request: request, deviceID: "local", hostName: "Mac"),
                                          sender: NoAnswers())
            let view = NSHostingView(rootView: ApprovalCardView(model: model, keyboardShortcuts: true,
                                                                requestMaxHeight: 140).frame(width: 300))
            return view.fittingSize.height
        }
        let short = height("echo hi"), tall = height(long)
        #expect(tall > short, "a longer request uses the scroll area")
        #expect(tall < short + 200, "bounded: \(tall) vs \(short)")
    }
}

struct NoAnswers: ApprovalAnswering {
    func sendApprovalAnswer(_ answer: ApprovalAnswer) async throws {}
}

// MARK: - E03 story 4: Settings → Notifications, iPhone push

struct StubPushControl: PushKeyControl {
    func importKey(keyID: String, teamID: String, privateKeyPEM: String) async throws {}
    func status() async throws -> HostPushStatus {
        HostPushStatus(requestID: .makeV7(), state: .ready, keyID: "KEY1234567", teamID: "TEAM123456")
    }
}

@MainActor @Suite struct PushSettingsTests {
    @Test func thePushRowRendersAndReadsReadyFromTheHost() async {
        let model = PushKeyModel(control: StubPushControl())
        await model.refresh()
        #expect(model.headline == "Push ready")
        let view = NSHostingView(rootView: NotificationsSettingsView(
            notifier: ApprovalNotifier(center: InertNotificationCenter()), pushKey: model))
        view.frame = NSRect(x: 0, y: 0, width: 540, height: 440)
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width > 0)
    }

    /// Hosted by XCTest the controller never launches, so there is no link and no push row model.
    @Test func noLinkNoPushModel() {
        #expect(AppController().pushKey == nil)
    }
}

/// A scripted `tetherd hooks`: `status` reads outdated (an earlier Tether's loopback hooks), `install --dry-run`
/// returns a diff. Anything else (a real write) fails.
final class OutdatedHookRunner: HookCommandRunning {
    private let calls = Mutex<[[String]]>([])
    var recorded: [[String]] { calls.withLock { $0 } }

    func run(_ arguments: [String]) async -> HookCommandResult {
        calls.withLock { $0.append(arguments) }
        switch (arguments.first, arguments.contains("--dry-run")) {
        case ("status", _):
            return HookCommandResult(exitCode: 0, output: #"{"installed":[],"missing":["PermissionRequest"],"outdated":["PermissionRequest"],"settings_path":"/tmp/x/settings.json","state":"partial"}"#)
        case ("install", true):
            return HookCommandResult(exitCode: 0, output: #"{"action":"install","changed":true,"diff":"-a\n+b\n","events":["PermissionRequest"],"original_sha256":"abc","settings_path":"/tmp/x/settings.json","written":false}"#)
        default:
            return HookCommandResult(exitCode: 70, output: "", errorOutput: "unexpected \(arguments)")
        }
    }
}

/// The upgrade window: outdated hooks raise one alert at launch; "Review update…" opens Settings → Agents on the
/// install diff, "Later" changes nothing. Nothing is ever written without the sheet's confirm.
@MainActor @Suite struct HookUpdateAlertTests {
    @Test func reviewOpensTheInstallDiff() async throws {
        let runner = OutdatedHookRunner()
        let controller = AppController(hookRunner: runner)
        var asked = 0
        controller.hookUpdateAlert = { asked += 1; return true }
        await controller.checkHooksAtLaunch()
        #expect(asked == 1)
        #expect(controller.hooks.needsUpdate)
        #expect(controller.settingsTab == .agents)
        for _ in 0..<100 where controller.hooks.proposal == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(controller.hooks.proposal?.action == .install)
        #expect(runner.recorded.allSatisfy { $0.first == "status" || $0.contains("--dry-run") }, "\(runner.recorded)")
    }

    @Test func laterLeavesOnlyThePanelRow() async throws {
        let runner = OutdatedHookRunner()
        let controller = AppController(hookRunner: runner)
        controller.hookUpdateAlert = { false }
        await controller.checkHooksAtLaunch()
        #expect(controller.hooks.needsUpdate, "the menu bar panel keeps its row")
        try await Task.sleep(for: .milliseconds(100))
        #expect(controller.hooks.proposal == nil)
        #expect(runner.recorded.allSatisfy { $0.first == "status" }, "\(runner.recorded)")
    }

    @Test func upToDateHooksRaiseNoAlert() async {
        let controller = AppController()
        var asked = 0
        controller.hookUpdateAlert = { asked += 1; return true }
        await controller.checkHooksAtLaunch()
        #expect(asked == 0, "the tests' runner is unavailable: unreadable, not outdated")
    }
}

/// A daemon double that records registration calls.
@MainActor
private final class RecordingDaemon: DaemonControlling {
    var registration: DaemonRegistration = .enabled
    var bundledBinaryChanged: Bool
    private(set) var calls: [String] = []
    /// What `register()` leaves the agent in (BTM may ask for approval again after a re-registration).
    var stateAfterRegister: DaemonRegistration?
    var unregisterFails = false
    init(changed: Bool) { bundledBinaryChanged = changed }
    func register() throws {
        calls.append("register")
        if let stateAfterRegister { registration = stateAfterRegister }
    }
    func unregister() async throws {
        calls.append("unregister")
        try await Task.sleep(for: .milliseconds(20))
        if unregisterFails { throw CocoaError(.fileNoSuchFile) }
    }
    func openLoginItemsSettings() { calls.append("openSettings") }
    func recordBundledBinary() { calls.append("record"); bundledBinaryChanged = false }
}

/// A rebuilt app keeps `CFBundleVersion` but changes `tetherd`; launchd refuses the new binary under the old
/// registration, so the app registers it again.
@Suite @MainActor struct RebuiltDaemonTests {
    @Test func aChangedDaemonWithNoHostIsRegisteredAgain() async throws {
        let daemon = RecordingDaemon(changed: true)
        let controller = AppController(daemon: daemon)
        controller.rebuiltHostGrace = .milliseconds(50)
        controller.checkBundledBinary()
        try await Task.sleep(for: .milliseconds(500))
        #expect(daemon.calls == ["unregister", "register", "record"])
    }

    @Test func anUnchangedDaemonIsLeftAlone() async throws {
        let daemon = RecordingDaemon(changed: false)
        let controller = AppController(daemon: daemon)
        controller.rebuiltHostGrace = .milliseconds(50)
        controller.checkBundledBinary()
        try await Task.sleep(for: .milliseconds(500))
        #expect(daemon.calls.isEmpty)
    }

    /// Start host on an agent macOS still lists as enabled but launchd no longer runs (`launchctl bootout`, KeepAlive
    /// given up): a bare `register()` succeeds without loading anything, so the agent is registered afresh.
    @Test func startHostOnAnEnabledButAbsentAgentReloadsIt() async throws {
        let daemon = RecordingDaemon(changed: false)
        let controller = AppController(daemon: daemon)
        controller.registerHost()
        try await Task.sleep(for: .milliseconds(300))
        #expect(daemon.calls == ["unregister", "register", "record"])
    }

    @Test func aReRegistrationAwaitingApprovalOpensLoginItems() async throws {
        let daemon = RecordingDaemon(changed: false)
        daemon.stateAfterRegister = .requiresApproval
        let controller = AppController(daemon: daemon)
        controller.registerHost()
        try await Task.sleep(for: .milliseconds(300))
        #expect(daemon.calls == ["unregister", "register", "record", "openSettings"])
    }

    /// After `launchctl bootout` the unregister may report the agent already gone: register it anyway.
    @Test func aFailedUnregisterStillRegisters() async throws {
        let daemon = RecordingDaemon(changed: false)
        daemon.unregisterFails = true
        let controller = AppController(daemon: daemon)
        controller.registerHost()
        try await Task.sleep(for: .milliseconds(300))
        #expect(daemon.calls == ["unregister", "register", "record"])
        #expect(controller.lastError == nil)
    }

    @Test func aSecondClickDuringARestartIsIgnored() async throws {
        let daemon = RecordingDaemon(changed: false)
        let controller = AppController(daemon: daemon)
        controller.registerHost()
        controller.registerHost()
        try await Task.sleep(for: .milliseconds(300))
        #expect(daemon.calls == ["unregister", "register", "record"])
    }

    @Test func startHostOnAnUnregisteredAgentRegistersIt() async throws {
        let daemon = RecordingDaemon(changed: false)
        daemon.registration = .notRegistered
        let controller = AppController(daemon: daemon)
        controller.registerHost()
        try await Task.sleep(for: .milliseconds(300))
        #expect(daemon.calls == ["register", "record"])
    }

    /// A Mac that never registered the agent reports `notFound` (BTM "record not found", observed on minim6 with the
    /// plist in the bundle): first launch registers it then too.
    @Test func launchRegistersAnAgentMacOSHasNoRecordOf() {
        #expect(DaemonRegistration.notRegistered.registersOnLaunch)
        #expect(DaemonRegistration.notFound.registersOnLaunch)
        #expect(!DaemonRegistration.enabled.registersOnLaunch)
        #expect(!DaemonRegistration.requiresApproval.registersOnLaunch)
    }

    @Test func startHostOnAnAgentMacOSHasNoRecordOfRegistersIt() async throws {
        let daemon = RecordingDaemon(changed: false)
        daemon.registration = .notFound
        let controller = AppController(daemon: daemon)
        controller.registerHost()
        try await Task.sleep(for: .milliseconds(300))
        #expect(daemon.calls == ["register", "record"])
    }

    @Test func theBundledDaemonHasACodeHash() {
        let hash = LaunchAgentDaemon.bundledCDHash()
        #expect(hash?.count == 40 || hash?.count == 64)
    }
}

/// UXQ-3 Copy Pairing Link, on a private named pasteboard (never the general one).
@MainActor @Suite struct PairingLinkClipboardTests {
    @Test func theLinkIsConcealedAndClearedOnlyIfUnchanged() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fr.lauriat.tether.test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let clipboard = GeneralPasteboardLinkClipboard(pasteboard: pasteboard)

        let token = clipboard.write("tether://pair?v=1&otp=x")
        #expect(pasteboard.string(forType: .string) == "tether://pair?v=1&otp=x")
        let types = pasteboard.types ?? []
        #expect(types.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")))
        #expect(types.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")))
        clipboard.clear(ifUnchangedSince: token)
        #expect(pasteboard.string(forType: .string) == nil)

        let second = clipboard.write("tether://pair?v=1&otp=y")
        pasteboard.clearContents()
        pasteboard.setString("owner's notes", forType: .string)
        clipboard.clear(ifUnchangedSince: second)
        #expect(pasteboard.string(forType: .string) == "owner's notes")
    }

    @Test func thePanelRendersTheCopyButton() async {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fr.lauriat.tether.test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let panel = PairingPanelModel(control: StaticPairingControl(),
                                      clipboard: GeneralPasteboardLinkClipboard(pasteboard: pasteboard),
                                      tickInterval: .seconds(3600))
        await panel.open()
        #expect(panel.canCopyLink)
        let view = NSHostingView(rootView: PairingPanelView(model: panel, dismiss: {}))
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width > 0)
        await panel.cancel()
    }

    /// The panel shows who paired once the host lists a new device.
    @Test func thePanelRendersWhoPaired() async {
        let control = GrowingPairingControl()
        let panel = PairingPanelModel(control: control, tickInterval: .seconds(3600))
        await panel.open()
        control.paired.withLock { $0 = [PairedDeviceRow(id: "d1", name: "iPhone", pairedAt: Date())] }
        await panel.tick()
        guard case .paired(let device) = panel.phase else {
            Issue.record("expected the paired state, got \(panel.phase)")
            return
        }
        #expect(device.name == "iPhone")
        let view = NSHostingView(rootView: PairingPanelView(model: panel, dismiss: {}))
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width > 0)
        await panel.cancel()
    }
}

private final class GrowingPairingControl: PairingControl {
    let paired = Mutex<[PairedDeviceRow]>([])
    func issuePairingCode() async throws -> PairingCode {
        PairingCode(uri: "tether://pair?v=1", expiresAt: Date().addingTimeInterval(300))
    }
    func cancelPairingCode() async throws {}
    func pairedDevices() async throws -> [PairedDeviceRow] { paired.withLock { $0 } }
    func revokeDevice(_ id: String) async throws {}
}

private struct StaticPairingControl: PairingControl {
    func issuePairingCode() async throws -> PairingCode {
        PairingCode(uri: "tether://pair?v=1", expiresAt: Date().addingTimeInterval(300))
    }
    func cancelPairingCode() async throws {}
    func pairedDevices() async throws -> [PairedDeviceRow] { [] }
    func revokeDevice(_ id: String) async throws {}
}
