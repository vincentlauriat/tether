import SwiftUI
import TetherClient
import TetherCore
import TetherUI

/// The one window: a cmux-style vertical sidebar (each host a group with its connection dot, its sessions as tabs
/// with their status and latest event) and the selected session's live terminal in the main area. The toolbar bell
/// opens the notification panel (inspector) with the pending approvals and the sessions that wait.
struct RemoteWindow: View {
    @Bindable var app: RemoteAppModel

    var body: some View {
        content
            // The identity is read after the window is up (a Keychain prompt must not hold it back).
            .task { await app.load() }
    }

    @ViewBuilder private var content: some View {
        if let error = app.startupError {
            ContentUnavailableView(error, systemImage: "exclamationmark.triangle")
        } else if let hosts = app.hosts, let pairing = app.pairing {
            NavigationSplitView {
                RemoteSidebar(app: app, hosts: hosts)
                    .navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 380)
            } detail: {
                detail(hosts)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    NotificationBell(pending: app.attention.pendingApprovalCount,
                                     unread: app.attention.unreadCount) {
                        app.isPanelShown.toggle()
                    }
                }
            }
            .inspector(isPresented: $app.isPanelShown) {
                NotificationPanel(app: app, hosts: hosts)
                    .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
            }
            .sheet(isPresented: $app.isAddingHost) {
                AddHostView(app: app, pairing: pairing)
            }
            .sheet(isPresented: Binding(get: { app.newSessionHostID != nil },
                                        set: { if !$0 { app.newSessionHostID = nil } })) {
                if let hostID = app.newSessionHostID, let link = hosts.link(hostID) {
                    NewSessionView(link: link) { session in
                        app.select(SessionRoute(hostID: hostID, session: session))
                    }
                }
            }
            .onChange(of: app.selection, initial: true) { _, route in
                app.pane.show(route, hosts: hosts)
                app.markShownRead()
            }
        } else {
            ProgressView("Opening Tether Remote…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func detail(_ hosts: PairedHostsModel) -> some View {
        if hosts.isEmpty {
            ContentUnavailableView {
                Label("No hosts yet", systemImage: "desktopcomputer")
            } description: {
                Text("Pair with a Mac or a server that runs tetherd: run tetherd pair there, then paste its link.")
            } actions: {
                Button("Add Host") { app.addHost() }
                    .buttonStyle(.borderedProminent)
            }
        } else if let route = app.pane.route, let model = app.pane.model, let link = hosts.link(route.hostID) {
            RemoteTerminalPane(model: model, link: link, ringed: app.attention.isUnread(route),
                               retry: { app.retry(route.hostID) }, onActivity: { app.markShownRead() })
                .id(route)
        } else {
            ContentUnavailableView("Select a session", systemImage: "terminal",
                                   description: Text("Pick a session in the sidebar to open its terminal."))
        }
    }
}

/// The toolbar bell: the number of pending approvals across the hosts (EXPERIENCE.md: a badge counts pending
/// approvals only), in approval orange.
struct NotificationBell: View {
    let pending: Int
    let unread: Int
    let toggle: () -> Void

    var body: some View {
        Button {
            toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: pending > 0 ? "bell.badge" : "bell")
                    .symbolRenderingMode(.hierarchical)
                if pending > 0 {
                    Text(verbatim: "\(pending)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(SessionStatus.ColorToken.onStatusApproval.color)
                        .padding(.horizontal, 5)
                        .background(SessionStatus.Tone.approval.color, in: Capsule())
                }
            }
        }
        .help("Notifications (⌘⇧I)")
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        switch pending {
        case 0: unread > 0 ? "Notifications, \(unread) unread" : "Notifications"
        case 1: "Notifications, 1 approval pending"
        default: "Notifications, \(pending) approvals pending"
        }
    }
}

/// Hosts as groups, sessions as tabs. A host that is not live shows its state line under its name ("Connecting to
/// {host}…", "Updated {age}", "Last seen {age}") and its last known sessions greyed. A host that lists
/// `session.create` has a + for New Session; a tab's menu offers Restart and Delete when its host lists them.
struct RemoteSidebar: View {
    @Bindable var app: RemoteAppModel
    let hosts: PairedHostsModel
    /// A running session's Restart or Delete, waiting for the owner's confirmation, and its host.
    @State private var pending: SessionCommand?
    @State private var pendingHost: String?
    @State private var failure: String?
    /// Sessions with a Restart or Delete under way: their actions are off until the host answers.
    @State private var inFlight: Set<WireID> = []

    var body: some View {
        List(selection: $app.selection) {
            ForEach(HostSidebar.groups(rows: hosts.rows, links: hosts.links)) { group in
                let link = hosts.link(group.hostID)
                Section {
                    if let link, link.isLive, group.tabs.isEmpty {
                        Text(link.emptyTitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(group.tabs) { tab in
                        SidebarTabRow(tab: tab, stale: link?.isLive != true,
                                      marked: app.attention.isUnread(tab.route))
                            .tag(tab.route)
                            .contextMenu { tabMenu(tab, link: link) }
                    }
                } header: {
                    SidebarHostHeader(group: group, status: hosts.rows.first { $0.id == group.hostID }?.status,
                                      link: link, newSession: { app.newSession(on: group.hostID) })
                }
            }
        }
        .listStyle(.sidebar)
        .sessionCommandDialogs(pending: $pending, failure: $failure) { command in
            if let pendingHost { run(command, on: pendingHost) }
        }
    }

    @ViewBuilder private func tabMenu(_ tab: HostSidebar.Tab, link: RemoteHostLink?) -> some View {
        if let link, let session = link.session(tab.route.session.sessionID) {
            let busy = inFlight.contains(session.sessionID)
            if link.canRestartSessions {
                Button("Restart") { request(.restart(session), on: link.hostID) }.disabled(busy)
            }
            if link.canRemoveSessions {
                Button("Delete", role: .destructive) { request(.delete(session), on: link.hostID) }.disabled(busy)
            }
        }
    }

    /// Asks first for a running session, runs at once for an ended one.
    private func request(_ command: SessionCommand, on hostID: String) {
        guard !inFlight.contains(command.session.sessionID) else { return }
        if command.needsConfirmation {
            pendingHost = hostID
            pending = command
        } else {
            run(command, on: hostID)
        }
    }

    private func run(_ command: SessionCommand, on hostID: String) {
        let id = command.session.sessionID
        guard let link = hosts.link(hostID), inFlight.insert(id).inserted else { return }
        Task {
            let outcome = await command.perform(on: link)
            app.apply(outcome, to: command, hostID: hostID)
            failure = outcome.failure
            inFlight.remove(id)
        }
    }
}

/// A host's name, its connection dot (with a label for VoiceOver) and, while not live, its state line.
struct SidebarHostHeader: View {
    let group: HostSidebar.Group
    let status: HostStatus?
    let link: RemoteHostLink?
    let newSession: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    // DESIGN.md: a status colour always comes with its own symbol, never colour alone.
                    Image(systemName: symbol)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(color)
                        .accessibilityHidden(true)
                    Text(group.name)
                        .font(.headline)
                    Spacer(minLength: 4)
                    if link?.canCreateSessions == true {
                        Button("New Session on \(group.name)", systemImage: "plus", action: newSession)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("New Session on \(group.name)")
                    }
                }
                if let status, let header = link?.header(status, now: context.date) {
                    HStack(spacing: 4) {
                        if let symbol = header.symbol {
                            Image(systemName: symbol)
                        }
                        Text(header.text)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityText(now: context.date))
        }
    }

    /// "{host}, {state}", then the state line when there is one ("Last seen …", "Connecting to …").
    private func accessibilityText(now: Date) -> String {
        var parts = [group.name, group.dot.label]
        if let status, let header = link?.header(status, now: now) { parts.append(header.text) }
        return parts.joined(separator: ", ")
    }

    private var symbol: String {
        switch group.dot {
        case .connected: "checkmark.circle.fill"
        case .connecting: "arrow.triangle.2.circlepath"
        case .offline: "moon.zzz"
        case .revoked: "xmark.circle"
        }
    }

    private var color: Color {
        switch group.dot {
        case .connected: .green
        case .connecting: .yellow
        case .offline: .gray
        case .revoked: .red
        }
    }
}

/// One session: its status badge, title, folder and latest event line, greyed while its host is not live; an
/// orange mark while it needs the owner and he has not looked (cleared by focus).
struct SidebarTabRow: View {
    let tab: HostSidebar.Tab
    let stale: Bool
    let marked: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            StatusBadge(status: tab.status, showsLabel: false)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: tab.title)
                    .lineLimit(1)
                if let folder = tab.folder {
                    Text(verbatim: folder)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                HStack(spacing: 4) {
                    Text(tab.status.label)
                    if let line = tab.eventLine {
                        Text(verbatim: "· \(line)")
                            .truncationMode(.middle)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if marked {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(SessionStatus.Tone.approval.color)
                    .padding(.top, 5)
                    .accessibilityHidden(true)
            }
        }
        .opacity(stale ? 0.55 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    /// "{title}, {folder}, {status}, {event}", and "unread" while marked.
    private var accessibilityText: String {
        var parts = [tab.title]
        if let folder = tab.folder { parts.append(folder) }
        parts.append(tab.status.label)
        if let line = tab.eventLine { parts.append(line) }
        if marked { parts.append("Unread") }
        return parts.joined(separator: ", ")
    }
}
