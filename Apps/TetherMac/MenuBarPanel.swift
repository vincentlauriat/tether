import SwiftUI
import TetherCore
import TetherUI

/// The menu bar extra's panel (EXPERIENCE.md#mac): host line, up to 8 sessions (click opens the terminal window),
/// New Session, Open Cockpit, Pair Device, Quit Host.
struct MenuBarPanel: View {
    let controller: AppController
    @Environment(\.openWindow) private var openWindow

    private var model: HostMenuModel { controller.model }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.state {
            case .notRunning(let reason):
                notRunning(reason)
            case .connecting:
                Label(model.hostLine, systemImage: "hourglass")
                    .foregroundStyle(.secondary)
            case .running:
                running
            }
            if let error = controller.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(12)
        .frame(width: 320)
    }

    private func notRunning(_ reason: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(HostMenuModel.notRunningTitle).font(.headline)
            if let reason {
                Text(reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button("Start host") { controller.registerHost() }
                .buttonStyle(.borderedProminent)
            Divider()
            Button("Quit Tether") { NSApp.terminate(nil) }
        }
    }

    private var running: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(model.hostLine, systemImage: "circle.fill")
                .labelStyle(HostLineStyle())
            if let title = controller.pendingUpdate.restartTitle {
                Button(title) {
                    guard controller.confirmRestart() else { return }
                    Task { await controller.restartHost() }
                }
            }
            Divider()
            if model.sessions.isEmpty {
                Text("No sessions").foregroundStyle(.secondary)
            }
            ForEach(model.menuSessions, id: \.sessionID) { session in
                Button { controller.openTerminal(session) } label: {
                    SessionRow(session: session).contentShape(Rectangle())
                }
                .help("Open in a terminal window")
            }
            if model.hiddenSessionCount > 0 {
                Button("Show all in Cockpit") { open("cockpit") }
            }
            Divider()
            Button("New Session…") { open("new-session") }
                .keyboardShortcut("n")
            Button("Open Cockpit") { open("cockpit") }
                .keyboardShortcut("0")
            Button("Pair Device…") { controller.openPairing() }
            Divider()
            Button("Quit Host") {
                guard controller.confirmQuit() else { return }
                Task { await controller.quitHost() }
            }
        }
        .buttonStyle(.plain)
    }

    private func open(_ id: String) {
        NSApp.activate()
        openWindow(id: id)
    }
}

private struct HostLineStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 7)).foregroundStyle(.green)
            configuration.title.font(.headline)
        }
    }
}

struct SessionRow: View {
    let session: SessionInfo

    var body: some View {
        let badge = SessionBadge.of(session)
        HStack(spacing: 8) {
            Image(systemName: badge.symbol)
                .foregroundStyle(badge.tone.color)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(session.name ?? "Session").lineLimit(1)
                if let cwd = session.cwd {
                    Text(cwd).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer()
            Text(badge.label).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

extension SessionBadge.Tone {
    var color: Color {
        switch self {
        case .approval: .orange
        case .error: .red
        case .running: .green
        case .idle: .secondary
        case .done: .blue
        }
    }
}
