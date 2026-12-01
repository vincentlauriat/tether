import SwiftUI
import TetherCore
import TetherUI

/// Settings (⌘,). Story 1.9 brings Devices: the paired list, Remove and Pair a Device.
struct SettingsView: View {
    let controller: AppController

    var body: some View {
        TabView {
            Tab("Devices", systemImage: "iphone") {
                DevicesSettingsView(controller: controller)
            }
        }
        .frame(width: 460, height: 320)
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
