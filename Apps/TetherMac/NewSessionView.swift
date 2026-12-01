import AppKit
import SwiftUI
import TetherUI

/// The New Session sheet (⌘N): a command preset and a working directory (EXPERIENCE.md#mac).
struct NewSessionView: View {
    let controller: AppController
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var preset: SessionPreset = .claudeCode
    @State private var customCommand = ""
    @State private var directory: URL? = FileManager.default.homeDirectoryForCurrentUser
    @State private var starting = false
    @State private var failure: String?

    private var canStart: Bool {
        !starting && preset.argv(customCommand: customCommand) != nil && controller.link != nil
    }

    var body: some View {
        Form {
            Picker("Command", selection: $preset) {
                ForEach(SessionPreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            if preset == .custom {
                TextField("Command", text: $customCommand, prompt: Text("npm run dev"))
                    .font(.system(.body, design: .monospaced))
            }
            LabeledContent("Working directory") {
                HStack {
                    Text(directory?.path(percentEncoded: false) ?? "Home")
                        .lineLimit(1).truncationMode(.head)
                    Button("Choose…", action: chooseDirectory)
                }
            }
            if let failure {
                Text(failure).foregroundStyle(.red).font(.callout)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismissWindow(id: "new-session") }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Start", action: start).disabled(!canStart)
            }
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = directory
        if panel.runModal() == .OK { directory = panel.url }
    }

    private func start() {
        starting = true
        failure = nil
        Task {
            do {
                try await controller.createSession(preset, customCommand: customCommand, directory: directory)
                dismissWindow(id: "new-session")
            } catch {
                failure = "Couldn't start the session: \(error.localizedDescription)"
            }
            starting = false
        }
    }
}

/// The cockpit window. Its content (agent statuses, Inbox) belongs to epic-multi-agent-cockpit.
struct CockpitView: View {
    let controller: AppController

    var body: some View {
        Group {
            if case .notRunning(let reason) = controller.model.state {
                ContentUnavailableView {
                    Label(HostMenuModel.notRunningTitle, systemImage: "bolt.horizontal.circle")
                } description: {
                    Text(reason ?? "")
                } actions: {
                    Button("Start host") { controller.registerHost() }
                }
            } else {
                ContentUnavailableView("Cockpit", systemImage: "rectangle.split.2x1",
                                       description: Text("Sessions and approvals arrive here in a later version."))
            }
        }
        .frame(minWidth: 480, minHeight: 320)
    }
}
