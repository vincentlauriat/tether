import SwiftUI
import TetherClient
import TetherCore
import TetherUI

/// Sessions (tab 1): every paired Mac as a section, its sessions sorted by attention with their display status, kept
/// current by the host (epic-multi-agent-cockpit story 3). Tapping a row pushes the live terminal; Review opens the
/// session's approval card. A host that accepts it offers New Session (+) in its header.
struct SessionsView: View {
    let app: AppModel
    let hosts: PairedHostsModel
    @Bindable var navigation: WindowNavigation
    @State private var newSession: NewSessionTarget?

    var body: some View {
        NavigationStack(path: $navigation.path) {
            List {
                ForEach(hosts.rows) { row in
                    if let link = hosts.link(row.id) {
                        HostSection(row: row, link: link, navigation: navigation) {
                            newSession = NewSessionTarget(link: link)
                        }
                    }
                }
            }
            .navigationTitle("Sessions")
            .refreshable { await hosts.connectAll() }
            .navigationDestination(for: SessionRoute.self) { route in
                if let link = hosts.link(route.hostID), let screen = navigation.screen {
                    TerminalScreen(app: app, link: link, route: route, screen: screen, navigation: navigation)
                }
            }
        }
        .newSessionSheet($newSession, navigation: navigation)
    }
}

/// A session the stack can push: its host and id, plus the record the row showed.
struct SessionRoute: Hashable {
    let hostID: String
    let session: SessionInfo

    static func == (lhs: SessionRoute, rhs: SessionRoute) -> Bool {
        lhs.hostID == rhs.hostID && lhs.session.sessionID == rhs.session.sessionID
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(hostID)
        hasher.combine(session.sessionID.string)
    }
}

/// One host: its header (name, and its state while not connected: "Connecting to {host}…", "Updated {age}", or
/// `moon.zzz` "Last seen {age}") and its sessions by attention, or the empty state. Rows keep their last known status,
/// greyed, while the host is not live.
struct HostSection: View {
    let row: PairedHostsModel.Row
    let link: RemoteHostLink
    let navigation: WindowNavigation
    /// Split view sidebar: rows are tagged for the list's selection instead of pushing (story 2.6).
    var selectable = false
    /// New Session (+) on this host; the window presents the sheet (not the list, which may recycle the section).
    var newSession: () -> Void = {}
    /// A running session's Restart or Delete, waiting for the owner's confirmation.
    @State private var pending: SessionCommand?
    @State private var failure: String?
    /// Sessions with a Restart or Delete under way: their actions are off until the host answers.
    @State private var inFlight: Set<WireID> = []

    // The section and its rows are the list's direct content: a sidebar row's selection tag must sit on the row the
    // List sees, so the 30 s clock lives inside each row and the header, never around the section (a TimelineView
    // around it hid the tags, and tapping a sidebar row opened nothing).
    var body: some View {
        Section {
            if link.isLive, link.sessions.isEmpty {
                ContentUnavailableView {
                    Label(link.emptyTitle, systemImage: "terminal")
                } description: {
                    Text(link.emptyMessage)
                }
            } else {
                ForEach(link.sessions, id: \.sessionID) { session in
                    sessionRow(session)
                }
            }
        } header: {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                HStack(spacing: 8) {
                    Text(link.name)
                    Spacer()
                    if let header = link.header(row.status, now: context.date) {
                        ConnectionCapsule(text: header.text, symbol: header.symbol)
                    }
                    if link.canCreateSessions {
                        Button("New Session on \(link.name)", systemImage: "plus") { newSession() }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .sessionCommandDialogs(pending: $pending, failure: $failure, run: run)
    }

    /// Asks first for a running session, runs at once for an ended one.
    private func request(_ command: SessionCommand) {
        guard !inFlight.contains(command.session.sessionID) else { return }
        if command.needsConfirmation { pending = command } else { run(command) }
    }

    private func run(_ command: SessionCommand) {
        let id = command.session.sessionID
        guard inFlight.insert(id).inserted else { return }
        Task {
            failure = await command.run(on: link, navigation: navigation)
            inFlight.remove(id)
        }
    }

    private func copyLastOutput(_ session: SessionInfo) {
        if let text = link.lastOutput(of: session.sessionID) { Copier.copy(text) }
    }

    @ViewBuilder private func sessionRow(_ session: SessionInfo) -> some View {
        let route = SessionRoute(hostID: row.id, session: session)
        let hostID = row.id
        let cockpitRow = TimelineView(.periodic(from: .now, by: 30)) { context in
            CockpitSessionRow(
                session: session, hostName: link.name,
                elapsed: SessionRowText.elapsed(since: link.lastActivity(of: session), now: context.date),
                stale: !link.isLive,
                review: link.pendingApproval(for: session.sessionID).map { card in
                    { navigation.review(ApprovalRoute(hostID: hostID, requestID: card.id)) }
                },
                open: { navigation.select(route) },
                copyLastOutput: link.holdsTerminal(session.sessionID) ? { copyLastOutput(session) } : nil,
                sidebar: selectable)
        }
        Group {
            if selectable {
                cockpitRow.tag(SidebarItem.session(route))
            } else {
                NavigationLink(value: route) { cockpitRow }
            }
        }
        // EXPERIENCE.md: the swipe never offers Approve or Deny. Delete and Restart show when the host accepts them.
        // No full swipe and no destructive role: the row must stay while a running session's Delete is confirmed.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if link.canRemoveSessions {
                Button("Delete", systemImage: "trash") { request(.delete(session)) }
                    .tint(.red)
            }
            if link.canRestartSessions {
                Button("Restart", systemImage: "arrow.clockwise") { request(.restart(session)) }
                    .tint(.orange)
            }
            if navigation.selected == route {
                Button("Detach", systemImage: "eject") { navigation.path = [] }
            }
            if link.holdsTerminal(session.sessionID) {
                Button("Copy last output", systemImage: "doc.on.doc") { copyLastOutput(session) }
                    .tint(.gray)
            }
        }
        .contextMenu {
            if UIApplication.shared.supportsMultipleScenes {
                Button("Open in New Window", systemImage: "macwindow.badge.plus") { SessionWindowActivity.open(route) }
            }
            if let cwd = session.cwd {
                Button("Copy cwd", systemImage: "folder") { Copier.copy(cwd) }
            }
            if link.canRestartSessions {
                Button("Restart", systemImage: "arrow.clockwise") { request(.restart(session)) }
            }
            if link.canRemoveSessions {
                Button("Delete", systemImage: "trash", role: .destructive) { request(.delete(session)) }
            }
        }
    }
}

/// The glass capsule of a non-normal connection state (DESIGN.md `connection-capsule`).
struct ConnectionCapsule: View {
    let text: String
    var symbol: String?
    /// No spinner (a settled state such as "Resumed…").
    var plain = false
    /// "3 keys queued", under the text.
    var detail: String?
    /// One action in the capsule (Cancel for the queue, Retry for an offline host).
    var action: (title: String, run: () -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol)
            } else if !plain {
                ProgressView().controlSize(.mini)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(text).font(.caption).lineLimit(2)
                if let detail {
                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let action {
                Button(action.title, action: action.run)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
        .textCase(nil)
        .accessibilityElement(children: .combine)
    }
}

/// Settings (tab 2): paired Macs (Add Mac, Remove), Security (Face ID gate), this device's id.
struct SettingsView: View {
    static func statusText(_ status: HostStatus) -> String {
        switch status {
        case .connecting: "Connecting…"
        case .connected(let sessions): sessions == 1 ? "Connected · 1 session" : "Connected · \(sessions) sessions"
        case .offline: "Offline"
        case .revoked: "Removed this device"
        }
    }

    let app: AppModel
    let hosts: PairedHostsModel
    @State private var removing: PairedHost?

    var body: some View {
        NavigationStack {
            Form {
                Section("Macs") {
                    ForEach(hosts.rows) { row in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.host.name)
                                Text(Self.statusText(row.status)).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove", role: .destructive) { removing = row.host }
                                .buttonStyle(.borderless)
                        }
                    }
                    Button("Add Mac", systemImage: "plus") {
                        app.pairing?.reset()
                        app.isAddingHost = true
                    }
                    if let error = hosts.errorMessage {
                        Text(error).foregroundStyle(.red).font(.footnote)
                    }
                }
                Section {
                    Toggle("Option as Meta", isOn: Binding(get: { app.optionAsMeta }, set: { app.optionAsMeta = $0 }))
                } header: {
                    Text("Terminal")
                } footer: {
                    Text("With a hardware keyboard, Option sends Esc-prefixed keys instead of special characters.")
                }
                NotificationSettingsSection(push: PushCoordinator.shared)
                Section {
                    Toggle(AppLockModel.settingTitle, isOn: Binding(get: { app.lock.requireFaceID },
                                                                     set: { app.lock.requireFaceID = $0 }))
                } header: {
                    Text("Security")
                }
                Section {
                    LabeledContent("Device ID", value: app.deviceID)
                        .font(.footnote.monospaced())
                } footer: {
                    Text("If Local Network is off for Tether, it reaches your Mac over Tailscale only.")
                }
            }
            .navigationTitle("Settings")
            .confirmationDialog("Remove \(removing?.name ?? "this Mac")?",
                                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    if let host = removing { Task { await hosts.remove(host.hostID) } }
                    removing = nil
                }
            } message: {
                Text("This \(app.deviceKind) forgets the Mac. Remove the device on the Mac too.")
            }
        }
    }
}

/// Settings → Notifications (E03 story 4 AC7): what the Mac pushes to this iPhone in v1. The host sends approvals,
/// waiting for input and errors, and never turn finished or done; nothing here is a switch, because the host does
/// not take per-device choices yet (no control without an effect).
struct NotificationSettingsSection: View {
    let push: PushCoordinator

    static let kinds: [(title: String, on: Bool)] = [
        ("Approvals", true), ("Waiting for input", true), ("Errors", true), ("Turn finished", false), ("Done", false),
    ]

    var body: some View {
        Section {
            switch push.permission {
            case .denied:
                Button("Turn On in Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            case .notDetermined:
                Button("Turn On Notifications") { Task { await push.requestPermission() } }
            default:
                EmptyView()
            }
            ForEach(Self.kinds, id: \.title) { kind in
                LabeledContent(kind.title, value: kind.on ? "On" : "Off")
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text(push.permission == .denied ? PushCoordinator.deniedText
                 : "Alerts never show the request itself; you review it in Tether.")
        }
    }
}
