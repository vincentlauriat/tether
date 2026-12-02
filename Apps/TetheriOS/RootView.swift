import SwiftUI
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
            case .background: Task { await app.enteredBackground() }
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
                HostsView(app: app, hosts: hosts)
                    .sheet(isPresented: Binding(get: { app.isAddingHost }, set: { app.isAddingHost = $0 })) {
                        PairingFlowView(model: pairing, onCancel: { app.isAddingHost = false }) {
                            Task { await app.finishPairing() }
                        }
                    }
            }
        }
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
