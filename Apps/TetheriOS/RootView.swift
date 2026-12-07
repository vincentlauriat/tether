import CryptoKit
import SwiftUI
import UIKit
import TetherClient
import TetherCore
import TetherUI

/// Not paired → the pairing welcome; a host that removed this device → the revoked state; otherwise the paired
/// hosts. A Face ID cover sits on top when the owner requires it.
struct RootView: View {
    let app: AppModel
    /// This window's selection and open terminal (story 2.6: one session per window).
    @State private var navigation = WindowNavigation()

    var body: some View {
        ZStack {
            content
            if app.lock.locked {
                LockCover { Task { await app.lock.didBecomeActive() } }
            }
        }
        .focusedSceneValue(\.tetherWindow, navigation)
        .onAppear { let app = app; navigation.onTerminalClosed = { app.terminalClosed() } }
        // Relaunch restore and the DEBUG terminal script: the first window that sees the request opens it.
        .onChange(of: app.openRequest, initial: true) { _, request in
            guard let request else { return }
            app.openRequest = nil
            navigation.select(request)
        }
        // A tapped alert (E03 story 4): the Inbox, open on that approval's card (navigation, not a sheet: a sheet
        // raised while the app launches can be dropped by SwiftUI).
        .onChange(of: app.approvalRequest, initial: true) { _, request in
            guard let request else { return }
            app.approvalRequest = nil
            navigation.openApproval(request)
        }
        // "Open in New Window" (iPad context menu): this window was opened for one session.
        .onContinueUserActivity(SessionWindowActivity.type) { activity in
            guard let target = SessionWindowActivity.target(activity) else { return }
            Task { await openWhenListed(target) }
        }
        #if DEBUG
        .task { await DebugPairing.injectIfRequested(app) }
        .task {
            DebugTerminal.loadIfRequested(app)
            await DebugTerminal.openIfRequested(app)
        }
        .task { await DebugWindow.run(app, navigation: navigation) }
        #endif
    }

    /// Selects the session once its host lists it (the new window may open before the link is live), up to 30 s.
    private func openWhenListed(_ target: (hostID: String, sessionID: WireID)) async {
        for _ in 0..<120 {
            if let session = app.hosts?.link(target.hostID)?.session(target.sessionID) {
                navigation.select(SessionRoute(hostID: target.hostID, session: session))
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    @ViewBuilder private var content: some View {
        if let error = app.startupError {
            ContentUnavailableView("Tether can't start", systemImage: "exclamationmark.triangle",
                                   description: Text(error))
        } else if let pairing = app.pairing, let hosts = app.hosts {
            if let revoked = hosts.revokedHost {
                RevokedView(app: app, host: revoked)
            } else if hosts.isEmpty {
                PairingFlowView(model: pairing) { Task { await app.finishPairing() } }
            } else {
                AdaptiveShell(app: app, hosts: hosts, navigation: navigation)
                    .sheet(isPresented: Binding(get: { app.isAddingHost }, set: { app.isAddingHost = $0 })) {
                        PairingFlowView(model: pairing, onCancel: { app.isAddingHost = false }) {
                            Task { await app.finishPairing() }
                        }
                    }
            }
        }
    }
}

/// The tab shell (EXPERIENCE.md, iPhone, and any window at compact width): Sessions, Inbox (orange count of pending
/// approvals only) and Settings.
struct MainTabs: View {
    let app: AppModel
    let hosts: PairedHostsModel
    @Bindable var navigation: WindowNavigation

    var body: some View {
        TabView(selection: $navigation.tab) {
            Tab("Sessions", systemImage: "terminal", value: MainTab.sessions) {
                SessionsView(app: app, hosts: hosts, navigation: navigation)
            }
            Tab("Inbox", systemImage: "tray", value: MainTab.inbox) {
                NavigationStack(path: $navigation.inboxPath) {
                    InboxList(hosts: hosts)
                        .navigationDestination(for: ApprovalRoute.self) { ApprovalDetail(hosts: hosts, route: $0) }
                }
            }
            .badge(hosts.inbox(now: Date()).badge)
            Tab("Settings", systemImage: "gearshape", value: MainTab.settings) {
                SettingsView(app: app, hosts: hosts)
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
    }
}

/// Full-screen state "This {device} was removed from {host}." with Pair again (EXPERIENCE.md, connection states).
struct RevokedView: View {
    let app: AppModel
    let host: PairedHost
    @State private var confirming = false

    var body: some View {
        ContentUnavailableView {
            Label(PairedHostsModel.revokedText(device: app.deviceKind, host: host), systemImage: "link.badge.plus")
        } description: {
            Text("To use Tether with \(host.name) again, pair this \(app.deviceKind) from Settings → Devices on the Mac.")
        } actions: {
            Button("Pair again") { confirming = true }
                .buttonStyle(.borderedProminent)
        }
        .confirmationDialog("Remove \(host.name) from this \(app.deviceKind)?", isPresented: $confirming,
                            titleVisibility: .visible) {
            Button("Remove and pair again", role: .destructive) { Task { await app.pairAgain(host) } }
        }
        .sheet(isPresented: Binding(get: { app.isAddingHost }, set: { app.isAddingHost = $0 })) {
            if let pairing = app.pairing {
                PairingFlowView(model: pairing, onCancel: { app.isAddingHost = false }) {
                    Task { await app.finishPairing() }
                }
            }
        }
    }
}

/// Hides every session until Face ID succeeds.
struct LockCover: View {
    let unlock: () -> Void

    var body: some View {
        ZStack {
            Rectangle().fill(.background).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
                Text("Tether is locked").font(.headline)
                Button("Unlock with Face ID", action: unlock).buttonStyle(.borderedProminent)
            }
        }
    }
}

#if DEBUG
/// Simulator-only path (DEBUG builds), for the terminal e2es: a one-shot file `tmp/tether-debug-terminal.json` in
/// the app's container names a session and what to do once its terminal is live, `{"session": "<name>", "type":
/// "<text>", "paste": true, "paste_text": "<text>", "paste_after_ms": 500, "confirm_after_ms": 3000}`. The app opens that session like a row
/// tap; `type` goes through the surface (the path a keystroke takes); `paste` presses the accessory bar's Paste key
/// (the system pasteboard, then the paste policy); a paste waiting for confirmation is noted in
/// `tmp/tether-paste-pending.json` (`{"lines": n}`, the count only) and `confirm_after_ms` later is confirmed as the
/// sheet's Paste button would. Not compiled into Release builds.
enum DebugTerminal {
    static let fileName = "tether-debug-terminal.json"

    struct Script: Decodable, Sendable {
        var session: String
        var type: String?
        var paste: Bool?
        /// Put on the pasteboard by the app itself just before `paste` (simctl pbcopy proved unreliable on a fresh
        /// simulator, and the app's own content skips the cross-app paste prompt, which a script cannot answer).
        var pasteText: String?
        var pasteAfterMs: Int?
        var confirmAfterMs: Int?

        enum CodingKeys: String, CodingKey {
            case session, type, paste
            case pasteText = "paste_text"
            case pasteAfterMs = "paste_after_ms"
            case confirmAfterMs = "confirm_after_ms"
        }
    }

    @MainActor static func loadIfRequested(_ app: AppModel) {
        let file = FileManager.default.temporaryDirectory.appending(path: fileName)
        guard let data = try? Data(contentsOf: file) else { return }
        try? FileManager.default.removeItem(at: file)
        app.debugScript = try? JSONDecoder().decode(Script.self, from: data)
    }

    /// Waits (up to 60 s) for the named session to be listed, then pushes its terminal.
    @MainActor static func openIfRequested(_ app: AppModel) async {
        for _ in 0..<240 {
            guard let script = app.debugScript, let hosts = app.hosts else { return }
            for row in hosts.rows {
                if let link = hosts.link(row.id), link.isLive,
                   let session = link.sessions.first(where: { $0.name == script.session }) {
                    app.openRequest = SessionRoute(hostID: row.id, session: session)
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// The terminal went live: run the script once (a keystroke during a replay is no longer dropped, story 2.3).
    @MainActor static func runIfRequested(_ app: AppModel, surface: (any TerminalSurface)?,
                                          terminal: TerminalSessionModel?) {
        guard let script = app.debugScript, let surface else { return }
        app.debugScript = nil
        if let text = script.type { surface.send(key: .text(text)) }
        guard script.paste == true else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(script.pasteAfterMs ?? 500))
            if let text = script.pasteText { UIPasteboard.general.string = text }
            surface.paste()
            guard let terminal, let pending = terminal.pendingPaste else { return }
            let note = FileManager.default.temporaryDirectory.appending(path: "tether-paste-pending.json")
            try? JSONSerialization.data(withJSONObject: ["lines": pending.lineCount]).write(to: note)
            guard let delay = script.confirmAfterMs else { return }
            try? await Task.sleep(for: .milliseconds(delay))
            terminal.confirmPaste()
        }
    }
}

/// Simulator-only path (DEBUG builds), for the window e2es (story 2.6): when the app container holds
/// `tmp/tether-window.on`, window n (1, 2, … in creation order) writes `tmp/tether-window-<n>.json` every 250 ms
/// (`{"layout", "session", "live", "font", "terminal", "sessions", "order", "chars"}`: shell, selected session name,
/// link live, font size, the terminal object's identity, the sidebar order, non-blank characters on the local view) and runs each line of a one-shot file
/// `tmp/tether-window-<n>-command`: a shortcut's action (`session 2`, `next`, `previous`, `font+`, `font-`,
/// `font0`, `clear`, `escape`, the functions ⌘1… run), `width compact|regular|auto` (overrides the size class the
/// shell sees; on iPhone Duo the outer and inner display), `hinge none|closed|partiallyOpen|fullyOpen|unknown|auto
/// [radians]` and `fold horizontal|vertical|auto` (story 2.7: the simulator cannot fold), `wait <ms>` (a burst of
/// changes, like a fold's) or `new-window`. The state's `layout` is `stack`, `split` or `tabletop`. Real key presses cannot be scripted on a headless simulator. Not in Release builds.
enum DebugWindow {
    @MainActor private static var windows = 0

    @MainActor static func run(_ app: AppModel, navigation: WindowNavigation) async {
        let directory = FileManager.default.temporaryDirectory
        guard FileManager.default.fileExists(atPath: directory.appending(path: "tether-window.on").path()) else {
            return
        }
        windows += 1
        let index = windows
        let commands = directory.appending(path: "tether-window-\(index)-command")
        let stateFile = directory.appending(path: "tether-window-\(index).json")
        while !Task.isCancelled {
            if let text = try? String(contentsOf: commands, encoding: .utf8) {
                try? FileManager.default.removeItem(at: commands)
                for line in text.split(whereSeparator: \.isNewline) {
                    await perform(String(line), app: app, navigation: navigation)
                }
            }
            DebugPush.tapIfRequested(app.push)
            let screen = navigation.screen
            let surface = screen?.surface
            var state: [String: Any] = [
                "layout": navigation.shownLayout.tabletop ? "tabletop" : navigation.shownLayout.tent ? "tent"
                    : navigation.shownLayout.shell == .split ? "split" : "stack",
                "session": navigation.selected?.session.name ?? NSNull(),
                "live": screen?.terminal?.link == .live,
                "font": surface?.fontSize ?? 0,
                "sessions": app.hosts.map { WindowNavigation.order($0).count } ?? 0,
                "order": (app.hosts.map(WindowNavigation.order) ?? []).map { $0.session.name ?? "" },
                "chars": surface.map { $0.text().filter { !$0.isWhitespace }.count } ?? 0,
            ]
            if let terminal = screen?.terminal { state["terminal"] = "\(ObjectIdentifier(terminal).hashValue)" }
            state["push_token"] = app.push.token ?? NSNull()
            state["push_permission"] = "\(app.push.permission)"
            state["push_tap"] = app.push.lastTap.map { "\($0.hostID)/\($0.requestID?.string ?? "-")" } ?? NSNull()
            state["host_ids"] = app.hosts?.rows.map(\.id) ?? []
            if let hosts = app.hosts { state.merge(cockpitState(hosts, navigation: navigation)) { _, new in new } }
            if let data = try? JSONSerialization.data(withJSONObject: state) {
                try? data.write(to: stateFile, options: [.atomic])
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// `oldest` or a `request_id`: the card it names, on any host.
    @MainActor private static func card(_ word: String?, hosts: PairedHostsModel) -> ApprovalCardModel? {
        let inbox = hosts.inbox(now: Date())
        if word == "oldest" { return inbox.oldest?.card }
        guard let id = word.flatMap(WireID.init(string:)) else { return nil }
        return hosts.links.values.lazy.compactMap { $0.inbox.card(id) }.first
    }

    /// The cockpit as this window shows it: rows in order with their status and Review, the Inbox (badge, pending
    /// cards with their status line and buttons, history lines), the sheet and the selected tab or sidebar item.
    @MainActor private static func cockpitState(_ hosts: PairedHostsModel,
                                                navigation: WindowNavigation) -> [String: Any] {
        let inbox = hosts.inbox(now: Date())
        let rows: [String] = WindowNavigation.order(hosts).map { route in
            let link = hosts.link(route.hostID)
            let review = link?.pendingApproval(for: route.session.sessionID) != nil
            return "\(route.session.name ?? "")|\(SessionStatus.of(route.session).label)|\(review ? "review" : "-")"
        }
        var cards: [[String: Any]] = []
        for link in hosts.links.values {
            for card in link.inbox.cards {
                cards.append(["request_id": card.id.string, "tool": card.card.request.tool,
                              "status": card.statusText() ?? "", "open": card.card.isOpen,
                              "buttons": card.card.buttons.visible])
            }
        }
        let selected = navigation.selected.flatMap { hosts.link($0.hostID)?.pendingApproval(for: $0.session.sessionID) }
        return [
            "rows": rows, "badge": inbox.badge, "pending": inbox.pending.map(\.id.string), "cards": cards,
            "history": inbox.history.map { $0.record.statusText(time: InboxHistoryRow.time) },
            "sheet": navigation.reviewSheet?.requestID.string ?? NSNull(),
            "inbox_open": navigation.showsInbox || navigation.tab == .inbox,
            "inbox_card": navigation.inboxPath.last?.requestID.string ?? NSNull(),
            "banner": selected?.id.string ?? NSNull(),
            "headers": hosts.rows.compactMap { row in hosts.link(row.id)?.header(row.status, now: Date())?.text },
        ]
    }

    @MainActor private static func perform(_ line: String, app: AppModel, navigation: WindowNavigation) async {
        let words = line.split(separator: " ").map(String.init)
        switch words.first {
        case "wait":
            try? await Task.sleep(for: .milliseconds(Int(words.dropFirst().first ?? "") ?? 0))
        case "hinge":
            let angle = words.count > 2 ? Double(words[2]) : nil
            navigation.forcedHinge = switch words.dropFirst().first {
            case "none": .some(nil)
            case "closed": HingeReading(status: .closed, angle: angle)
            case "partiallyOpen": HingeReading(status: .partiallyOpen, angle: angle)
            case "fullyOpen": HingeReading(status: .fullyOpen, angle: angle)
            case "unknown": HingeReading(status: .unknown, angle: angle)
            default: nil
            }
        case "fold":
            navigation.forcedFold = switch words.dropFirst().first {
            case "horizontal": .horizontal
            case "vertical": .vertical
            default: nil
            }
        case "width":
            navigation.forcedWidth = switch words.dropFirst().first {
            case "compact": .compact
            case "regular": .regular
            default: nil
            }
            // The trait itself, as a display change sets it, so UIKit-backed views (the split view's collapse)
            // follow too. The e2es that use it run one window at a time.
            let root = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
            switch navigation.forcedWidth {
            case .regular: root?.traitOverrides.horizontalSizeClass = .regular
            case .compact: root?.traitOverrides.horizontalSizeClass = .compact
            default: root?.traitOverrides.remove(UITraitHorizontalSizeClass.self)
            }
        case "new-window":
            UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(role: .windowApplication),
                                                      errorHandler: nil)
        case "approve", "deny":
            // The card's buttons call `tap`; this is that path (a headless simulator cannot tap).
            guard let hosts = app.hosts, let card = card(words.dropFirst().first, hosts: hosts) else { return }
            await card.tap(words.first == "approve" ? .approve : .deny)
        case "review", "open-new-window", "copy-cwd", "copy-output", "detach":
            // A row's Review button, its context menu and swipe actions, by session name.
            guard let hosts = app.hosts, let name = words.dropFirst().first,
                  let route = WindowNavigation.order(hosts).first(where: { $0.session.name == name }),
                  let link = hosts.link(route.hostID) else { return }
            switch words.first {
            case "review":
                if let card = link.pendingApproval(for: route.session.sessionID) {
                    navigation.review(ApprovalRoute(hostID: route.hostID, requestID: card.id))
                }
            case "open-new-window": SessionWindowActivity.open(route)
            case "copy-cwd": if let cwd = route.session.cwd { Copier.copy(cwd) }
            case "copy-output": if let text = link.lastOutput(of: route.session.sessionID) { Copier.copy(text) }
            default: if navigation.selected == route { navigation.path = [] }
            }
        case "close-sheet":
            navigation.reviewSheet = nil
        case "tab":
            navigation.tab = switch words.dropFirst().first {
            case "inbox": .inbox
            case "settings": .settings
            default: .sessions
            }
        default:
            if let command = WindowCommand(debugName: line), let hosts = app.hosts {
                navigation.perform(command, hosts: hosts)
            }
        }
    }
}

/// Simulator-only path (DEBUG builds), for the size e2e (story 2.5): when the app container holds `tmp/tether-size.on`,
/// the open terminal writes `tmp/tether-size.json` every 250 ms (`{"owner": bool, "grid": [c, r], "fit": [c, r],
/// "pinned": bool}`), and a file `tmp/tether-debug-type` is typed through the surface (the keystroke path), then
/// deleted. Not in Release builds.
enum DebugSize {
    @MainActor static func watch(_ terminal: TerminalSessionModel, surface: any TerminalSurface) {
        let directory = FileManager.default.temporaryDirectory
        guard FileManager.default.fileExists(atPath: directory.appending(path: "tether-size.on").path()) else { return }
        Task { @MainActor [weak terminal, weak surface] in
            while let terminal, let surface {
                let trigger = directory.appending(path: "tether-debug-type")
                if terminal.link == .live, let text = try? String(contentsOf: trigger, encoding: .utf8) {
                    try? FileManager.default.removeItem(at: trigger)
                    surface.send(key: .text(text))
                }
                let state: [String: Any] = [
                    "owner": terminal.isSizeOwner, "pinned": surface.pinnedGrid != nil,
                    "grid": [surface.size.columns, surface.size.rows],
                    "fit": [surface.fittingSize.columns, surface.fittingSize.rows],
                ]
                if let data = try? JSONSerialization.data(withJSONObject: state) {
                    try? data.write(to: directory.appending(path: "tether-size.json"), options: [.atomic])
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}

/// Simulator-only path (DEBUG builds), for the clipboard e2e: when the app container holds `tmp/tether-clipboard.on`,
/// every OSC 52 write the terminal applies appends `{"sha256": …, "readback": true|false}` to
/// `tmp/tether-clipboard.jsonl`: the digest of the text, and whether `UIPasteboard` returns it when read back. The
/// text itself is never written. Not in Release builds.
enum DebugClipboard {
    @MainActor static func recordWrite(_ text: String) {
        let directory = FileManager.default.temporaryDirectory
        guard FileManager.default.fileExists(atPath: directory.appending(path: "tether-clipboard.on").path()) else {
            return
        }
        let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        let line: [String: Any] = ["sha256": digest, "readback": UIPasteboard.general.string == text]
        guard var data = try? JSONSerialization.data(withJSONObject: line) else { return }
        data.append(0x0A)
        let file = directory.appending(path: "tether-clipboard.jsonl")
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: file)
        }
    }
}

/// Simulator-only path (DEBUG builds), for the resume e2e: when the app container holds `tmp/tether-transcript.on`,
/// every host byte the open terminal draws is appended to `tmp/tether-transcript.jsonl` with its offset
/// (`{"seq":…,"len":…,"b64":…}`), and each snapshot as `{"snapshot":<snap_seq>}`. The e2e checks the segments are
/// contiguous and equal to the host's `scrollback.log`: nothing missing, nothing twice. Not in Release builds.
enum DebugTranscript {
    @MainActor static func record(_ terminal: TerminalSessionModel, hostID: String) {
        let directory = FileManager.default.temporaryDirectory
        guard FileManager.default.fileExists(atPath: directory.appending(path: "tether-transcript.on").path()) else {
            return
        }
        let file = directory.appending(path: "tether-transcript.jsonl")
        // A relaunch on the cached screen: the grid holds the host bytes below this cursor (0 when it restarts).
        if terminal.showsCachedScreen { append(["restore": terminal.restoredCursor ?? 0], to: file) }
        terminal.onHostBytes = { [weak terminal] seq, bytes, snapshot in
            append(snapshot ? ["snapshot": seq] : ["seq": seq, "len": bytes.count, "b64": bytes.base64EncodedString()],
                   to: file)
            guard snapshot else { return }
            // Once the repaint has drawn: the gap marker line as the grid holds it (it sits in the scrollback).
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                let marker = terminal?.outputText().split(separator: "\n").last { $0.contains("not available") }
                append(["marker": marker.map(String.init) ?? ""], to: file)
            }
        }
    }

    private static func append(_ line: [String: Any], to file: URL) {
        guard var data = try? JSONSerialization.data(withJSONObject: line) else { return }
        data.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: file)
        }
    }
}

/// Simulator-only path (DEBUG builds): the simulator has no camera, so a harness drops the scanned text in a one-shot
/// file, `tmp/tether-debug-pairing-uri` in the app's container; the app reads it, deletes it, and pairs with it.
/// (Not the launch environment: the simulator's launch services log the child environment, code included.)
/// Not compiled into Release builds; the text is never logged or kept.
enum DebugPairing {
    static let fileName = "tether-debug-pairing-uri"

    @MainActor static func injectIfRequested(_ app: AppModel) async {
        let file = FileManager.default.temporaryDirectory.appending(path: fileName)
        guard let data = try? Data(contentsOf: file) else { return }
        try? FileManager.default.removeItem(at: file)
        guard let pairing = app.pairing, app.hosts?.isEmpty == true else { return }
        await pairing.scanned(String(decoding: data, as: UTF8.self))
    }
}
#endif
