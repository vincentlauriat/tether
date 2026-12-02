import SwiftUI
import TetherClient
import TetherCore
import TetherUI

/// Sessions (tab 1): every paired Mac as a section, with its sessions (name, cwd, Running/Exited) kept current by
/// the host. Tapping a row pushes the live terminal. Nothing here creates a session (UXD-10).
struct SessionsView: View {
    let app: AppModel
    let hosts: PairedHostsModel
    @Bindable var navigation: WindowNavigation

    var body: some View {
        NavigationStack(path: $navigation.path) {
            List {
                ForEach(hosts.rows) { row in
                    if let link = hosts.link(row.id) {
                        HostSection(row: row, link: link)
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

/// One host: its header (name, and the capsule while not connected) and its sessions or the empty state.
struct HostSection: View {
    let row: PairedHostsModel.Row
    let link: RemoteHostLink
    /// Split view sidebar: rows are tagged for the list's selection instead of pushing (story 2.6).
    var selectable = false

    var body: some View {
        Section {
            if link.isLive, link.sessions.isEmpty {
                ContentUnavailableView {
                    Label(link.emptyTitle, systemImage: "terminal")
                } description: {
                    Text(RemoteHostLink.emptyMessage)
                }
            } else {
                ForEach(link.sessions, id: \.sessionID) { session in
                    let route = SessionRoute(hostID: row.id, session: session)
                    if selectable {
                        SessionRow(session: session).tag(SidebarItem.session(route))
                    } else {
                        NavigationLink(value: route) {
                            SessionRow(session: session)
                        }
                    }
                }
            }
        } header: {
            HStack(spacing: 8) {
                Text(link.name)
                Spacer()
                if let text = Self.headerStatus(row.status, link: link) {
                    ConnectionCapsule(text: text, symbol: row.status == .connecting ? nil : "moon.zzz")
                }
            }
        }
    }

    static func headerStatus(_ status: HostStatus, link: RemoteHostLink) -> String? {
        switch status {
        case .connecting: link.connectingText
        case .connected: nil
        case .offline: "\(link.name) is asleep or offline."
        case .revoked: "Removed this device"
        }
    }
}

/// Name, cwd basename and running or exited state (epic boundary: no agent status here).
struct SessionRow: View {
    let session: SessionInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(session.displayTitle).font(.headline).lineLimit(1)
            HStack(spacing: 6) {
                Label(session.state == .exited ? "Exited" : "Running",
                      systemImage: session.state == .exited ? "stop.circle" : "waveform")
                    .labelStyle(.titleAndIcon)
                if let cwd = session.cwdBasename, session.name != nil {
                    Text("·")
                    Text(cwd).lineLimit(1)
                }
            }
            .font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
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
