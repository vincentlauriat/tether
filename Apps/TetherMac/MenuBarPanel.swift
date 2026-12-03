import SwiftUI
import TetherCore
import TetherUI

/// The menu bar extra's panel (EXPERIENCE.md#mac): host line, up to 8 sessions in the cockpit's attention order
/// (click opens the terminal window), pending approvals on the shared card with inline Deny and Approve
/// (epic-multi-agent-cockpit story 2), New Session, Open Cockpit, Pair Device, Quit Host.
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
            if controller.hooks.needsUpdate {
                Divider()
                // The upgrade window: until the owner installs the current hooks, approvals do not reach Tether.
                Button { controller.reviewHookUpdate() } label: {
                    Label(ClaudeHooksModel.updateTitle, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(SessionStatus.Tone.approval.color)
                }
                .help(ClaudeHooksModel.updateMessage)
            }
            if let error = controller.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(12)
        .frame(width: 320)
        .task { await controller.hooks.refresh() }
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
            approvals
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

    /// Pending approvals, oldest first: each card shows the whole request before its buttons (INV-7); ⌘⏎ / ⌘⌫ act
    /// only on the card that has focus.
    @ViewBuilder private var approvals: some View {
        if let pending = controller.inbox?.pending, !pending.isEmpty {
            Divider()
            HStack {
                Text("Approvals").font(.headline)
                Spacer()
                InboxBadge(count: pending.count)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(pending) { card in
                        ApprovalCardView(model: card, keyboardShortcuts: true, requestMaxHeight: 140)
                    }
                }
            }
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
            .buttonStyle(.automatic)
        }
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

/// A session in the menu bar panel and the Open Session window: status badge, title and cwd.
struct SessionRow: View {
    let session: SessionInfo

    var body: some View {
        HStack(spacing: 8) {
            StatusBadge(status: SessionStatus.of(session), showsLabel: false)
            VStack(alignment: .leading, spacing: 0) {
                Text(session.rowTitle).lineLimit(1)
                if let cwd = session.cwd {
                    Text(cwd).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer()
            Text(SessionStatus.of(session).label).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
