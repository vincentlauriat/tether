import SwiftUI
import TetherCore
import TetherUI

/// Settings (⌘,). Story 1.9 brings Devices: the paired list, Remove and Pair a Device; epic-multi-agent-cockpit
/// story 2 brings Notifications (approvals while the cockpit is closed); E03 story 2 brings Agents (Claude Code
/// hooks) and story 4 the iPhone push key under Notifications.
struct SettingsView: View {
    @Bindable var controller: AppController

    var body: some View {
        TabView(selection: $controller.settingsTab) {
            Tab("Devices", systemImage: "iphone", value: SettingsTab.devices) {
                DevicesSettingsView(controller: controller)
            }
            Tab("Notifications", systemImage: "bell.badge", value: SettingsTab.notifications) {
                NotificationsSettingsView(notifier: controller.notifier)
            }
            Tab("Agents", systemImage: "cpu", value: SettingsTab.agents) {
                AgentsSettingsView(hooks: controller.hooks)
            }
        }
        .frame(width: 520, height: 360)
    }
}

enum SettingsTab: String, Hashable {
    case devices, notifications, agents
}

struct DevicesSettingsView: View {
    let controller: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let devices = controller.devices {
                list(devices)
            } else {
                Text("The Tether host isn't running.").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Pair a Device…") { controller.openPairing() }
                    .disabled(controller.link == nil)
            }
        }
        .padding(20)
        .task { await controller.devices?.reload() }
    }

    @ViewBuilder private func list(_ devices: DevicesListModel) -> some View {
        if devices.devices.isEmpty {
            ContentUnavailableView("No paired devices", systemImage: "iphone.slash",
                                   description: Text("Pair an iPhone or iPad to reach your sessions from it."))
        } else {
            List(devices.devices) { device in
                HStack {
                    VStack(alignment: .leading) {
                        Text(device.name)
                        Text("Paired \(device.pairedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove", role: .destructive) {
                        Task { await devices.remove(device.id) }
                    }
                }
            }
        }
        if let error = devices.errorMessage {
            Text(error).font(.callout).foregroundStyle(.red)
        }
    }
}

/// ⌘O: pick a session to open in a terminal window.
struct OpenSessionView: View {
    let controller: AppController
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var selection: WireID?

    var body: some View {
        VStack(spacing: 0) {
            if controller.model.sessions.isEmpty {
                ContentUnavailableView("No sessions", systemImage: "terminal",
                                       description: Text("Start one with New Session (⌘N)."))
            } else {
                List(controller.model.sessions, id: \.sessionID, selection: $selection) { session in
                    SessionRow(session: session)
                        .tag(session.sessionID)
                }
                .contextMenu(forSelectionType: WireID.self) { _ in
                } primaryAction: { ids in
                    open(ids.first)
                }
            }
        }
        .frame(width: 420, height: 300)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismissWindow(id: "open-session") }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Open") { open(selection) }
                    .disabled(selection == nil)
            }
        }
    }

    private func open(_ id: WireID?) {
        guard let id, let session = controller.model.sessions.first(where: { $0.sessionID == id }) else { return }
        controller.openTerminal(session)
        dismissWindow(id: "open-session")
    }
}

/// Settings → Notifications (EXPERIENCE.md#permission-states, Notifications (Mac)): what happens when an approval
/// arrives with the cockpit closed, and a warning when notifications are off.
struct NotificationsSettingsView: View {
    let notifier: ApprovalNotifier

    var body: some View {
        Form {
            switch notifier.permission {
            case .allowed:
                Label("An approval that arrives while the cockpit is closed shows a notification.",
                      systemImage: "bell")
            case .notDetermined:
                Label("Tether asks the first time an approval arrives while the cockpit is closed.",
                      systemImage: "bell")
            case .denied:
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notifications are off.")
                        Text("You'll see approvals only in the menu bar, where the icon shows an orange dot while one "
                             + "is pending, and in the cockpit.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(SessionStatus.Tone.approval.color)
                }
                Button("Open Notification Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task { await notifier.refresh() }
    }
}
