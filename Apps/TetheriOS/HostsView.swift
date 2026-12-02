import SwiftUI
import TetherClient
import TetherUI

/// The paired Macs and whether each answered. The session list and the live terminal arrive in story 2.2.
struct HostsView: View {
    let app: AppModel
    let hosts: PairedHostsModel
    @State private var showingSettings = false

    var body: some View {
        NavigationStack {
            List(hosts.rows) { row in
                HStack(spacing: 12) {
                    Image(systemName: "desktopcomputer").foregroundStyle(.tint).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.host.name).font(.headline)
                        Text(Self.statusText(row.status)).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            .navigationTitle("Macs")
            .refreshable { await hosts.connectAll() }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                }
            }
            .sheet(isPresented: $showingSettings) { SettingsView(app: app, hosts: hosts) }
        }
    }

    static func statusText(_ status: HostStatus) -> String {
        switch status {
        case .connecting: "Connecting…"
        case .connected(let sessions): sessions == 1 ? "Connected · 1 session" : "Connected · \(sessions) sessions"
        case .offline: "Offline"
        case .revoked: "Removed this device"
        }
    }
}

/// Settings: paired Macs (Add Mac, Remove), Security (Face ID gate), this device's id.
struct SettingsView: View {
    let app: AppModel
    let hosts: PairedHostsModel
    @Environment(\.dismiss) private var dismiss
    @State private var removing: PairedHost?

    var body: some View {
        NavigationStack {
            Form {
                Section("Macs") {
                    ForEach(hosts.rows) { row in
                        HStack {
                            Text(row.host.name)
                            Spacer()
                            Button("Remove", role: .destructive) { removing = row.host }
                                .buttonStyle(.borderless)
                        }
                    }
                    Button("Add Mac", systemImage: "plus") {
                        dismiss()
                        app.pairing?.reset()
                        app.isAddingHost = true
                    }
                    if let error = hosts.errorMessage {
                        Text(error).foregroundStyle(.red).font(.footnote)
                    }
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
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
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
