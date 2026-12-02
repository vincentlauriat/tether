import SwiftUI
import UIKit
import TetherClient
import TetherUI

/// Not paired → the pairing welcome; a host that removed this device → the revoked state; otherwise the paired
/// hosts. A Face ID cover sits on top when the owner requires it.
struct RootView: View {
    let app: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            content
            if app.lock.locked {
                LockCover { Task { await app.lock.didBecomeActive() } }
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: Task { await app.becameActive() }
            case .inactive: app.resignedActive()
            case .background:
                // Started now, not inside the task: iOS may suspend the app before the task first runs.
                let token = UIApplication.shared.beginBackgroundTask(withName: "Close Tether links")
                Task {
                    await app.enteredBackground()
                    if token != .invalid { UIApplication.shared.endBackgroundTask(token) }
                }
            default: break
            }
        }
        #if DEBUG
        .task { await DebugPairing.injectIfRequested(app) }
        #endif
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
                MainTabs(app: app, hosts: hosts)
                    .sheet(isPresented: Binding(get: { app.isAddingHost }, set: { app.isAddingHost = $0 })) {
                        PairingFlowView(model: pairing, onCancel: { app.isAddingHost = false }) {
                            Task { await app.finishPairing() }
                        }
                    }
            }
        }
    }
}

/// The tab shell (EXPERIENCE.md, iPhone): Sessions and Settings. The Inbox tab arrives with approvals (E03).
struct MainTabs: View {
    let app: AppModel
    let hosts: PairedHostsModel

    var body: some View {
        TabView {
            Tab("Sessions", systemImage: "terminal") {
                SessionsView(app: app, hosts: hosts, path: Binding(get: { app.sessionsPath },
                                                                    set: { app.sessionsPath = $0 }))
            }
            Tab("Settings", systemImage: "gearshape") {
                SettingsView(app: app, hosts: hosts)
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        #if DEBUG
        .task {
            DebugTerminal.loadIfRequested(app)
            await DebugTerminal.openIfRequested(app)
        }
        #endif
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
/// Simulator-only path (DEBUG builds), for the terminal e2e: a one-shot file `tmp/tether-debug-terminal.json` in
/// the app's container names a session and the text to type, `{"session": "<name>", "type": "<text>"}`. The app
/// opens that session like a row tap, and once the terminal is live types the text through the surface, the path
/// a keystroke takes (surface → `TerminalSessionModel` → host link). Not compiled into Release builds.
enum DebugTerminal {
    static let fileName = "tether-debug-terminal.json"

    struct Script: Decodable, Sendable {
        var session: String
        var type: String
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
                    app.sessionsPath = [SessionRoute(hostID: row.id, session: session)]
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// The terminal went live: type the script's text once, through the surface (a keystroke during a replay is no
    /// longer dropped, story 2.3).
    @MainActor static func typeIfRequested(_ app: AppModel, into surface: (any TerminalSurface)?) {
        guard let text = app.debugScript?.type, let surface else { return }
        app.debugScript = nil
        surface.send(key: .text(text))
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
