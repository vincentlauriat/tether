import SwiftUI
import UniformTypeIdentifiers
import TetherCore
import TetherUI

/// Settings (⌘,). Story 1.9 brings Devices: the paired list, Remove and Pair a Device; epic-multi-agent-cockpit
/// story 2 brings Notifications (approvals while the cockpit is closed); E03 story 2 brings Agents (Claude Code
/// hooks) and story 4 the iPhone push key under Notifications.
struct SettingsView: View {
    @Bindable var controller: AppController

    var body: some View {
        TabView(selection: $controller.settingsTab) {
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) {
                GeneralSettingsView(loginItem: controller.loginItem)
            }
            Tab("Devices", systemImage: "iphone", value: SettingsTab.devices) {
                DevicesSettingsView(controller: controller)
            }
            Tab("Notifications", systemImage: "bell.badge", value: SettingsTab.notifications) {
                NotificationsSettingsView(notifier: controller.notifier, pushKey: controller.pushKey)
            }
            Tab("Agents", systemImage: "cpu", value: SettingsTab.agents) {
                AgentsSettingsView(hooks: controller.hooks)
            }
        }
        .frame(width: 540, height: 440)
    }
}

enum SettingsTab: String, Hashable {
    case general, devices, notifications, agents
}

/// Tether lives in the menu bar; this opens it at login so the icon is back after a restart.
struct GeneralSettingsView: View {
    let loginItem: LoginItemModel

    var body: some View {
        Form {
            Toggle("Open Tether at login", isOn: Binding(get: { loginItem.isEnabled },
                                                        set: { loginItem.setEnabled($0) }))
                .disabled(!loginItem.isInstalled && !loginItem.isEnabled)
            if !loginItem.isInstalled {
                Text("Move Tether to the Applications folder to open it at login.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if loginItem.requiresApproval {
                Text("Approve Tether in System Settings → General → Login Items.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text("The host keeps your sessions running whether or not the app is open.")
                .font(.callout).foregroundStyle(.secondary)
            if let error = loginItem.errorMessage {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        }
        .padding(20)
        .onAppear { loginItem.refresh() }
    }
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
    let pushKey: PushKeyModel?

    var body: some View {
        Form {
            Section("On this Mac") {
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
            Section("iPhone push") {
                if let pushKey {
                    PushKeySection(model: pushKey)
                } else {
                    Text("The Tether host isn't running.").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .task { await notifier.refresh() }
        .task { await pushKey?.refresh() }
    }
}

/// Settings → Notifications, iPhone push (E03 story 4 AC1; EXPERIENCE.md#mac): the APNs key that lets this Mac
/// send content-free alerts to the paired iPhone. The `.p8` goes to tetherd (`host.key_import`), which keeps it in
/// the login Keychain only; this window never shows or keeps the key.
struct PushKeySection: View {
    @Bindable var model: PushKeyModel

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.headline)
                if !model.detail.isEmpty {
                    Text(model.detail).font(.callout).foregroundStyle(.secondary)
                }
            }
        } icon: {
            switch model.state {
            case .ready: Image(systemName: "checkmark.circle.fill").foregroundStyle(SessionStatus.Tone.running.color)
            case .rejected: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(SessionStatus.Tone.error.color)
            default: Image(systemName: "iphone.radiowaves.left.and.right").foregroundStyle(.secondary)
            }
        }
        TextField("Team ID", text: $model.teamID, prompt: Text("10 characters"))
        TextField("Key ID", text: $model.keyID, prompt: Text("10 characters"))
        HStack {
            Text(model.keyFile?.lastPathComponent ?? "No key file chosen")
                .foregroundStyle(model.keyFile == nil ? .secondary : .primary)
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Choose .p8 File…") { choose() }
            Button(model.state == .notConfigured ? "Import" : "Import New Key") { Task { await model.importKey() } }
                .disabled(!model.canImport)
                .keyboardShortcut(.defaultAction)
        }
        if model.busy { ProgressView().controlSize(.small) }
        if let error = model.errorMessage {
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(SessionStatus.Tone.error.color)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose your APNs key"
        panel.message = "The AuthKey_….p8 file from Apple Developer → Keys."
        panel.allowedContentTypes = [UTType(filenameExtension: "p8") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK { model.keyFile = panel.url }
    }
}
