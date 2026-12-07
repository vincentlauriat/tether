import SwiftUI
import TetherClient
import TetherCore
import TetherUI

/// New Session on a host from the iPhone or iPad: the Mac's presets (Claude Code, Codex, OpenCode, Shell, a custom
/// command) and an optional folder on the host. The host runs it through the owner's login shell; once started, the
/// session opens.
struct NewSessionSheet: View {
    let link: RemoteHostLink
    let navigation: WindowNavigation
    @Environment(\.dismiss) private var dismiss
    @State private var preset: SessionPreset = .claudeCode
    @State private var customCommand = ""
    @State private var directory = ""
    @State private var starting = false
    @State private var failure: String?

    private var canStart: Bool {
        !starting && link.canCreateSessions && preset.argv(customCommand: customCommand) != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Command", selection: $preset) {
                        ForEach(SessionPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    if preset == .custom {
                        TextField("Command", text: $customCommand, prompt: Text("npm run dev"))
                            .font(.system(.body, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                Section {
                    TextField("Folder", text: $directory, prompt: Text("Home folder"))
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Folder on \(link.name)")
                } footer: {
                    Text("A full path, or ~/ for your home folder. Leave it empty to start in your home folder.")
                }
                if let failure {
                    Text(failure).foregroundStyle(.red).font(.callout)
                }
            }
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start", action: start).disabled(!canStart)
                }
            }
        }
    }

    private func start() {
        starting = true
        failure = nil
        Task {
            defer { starting = false }
            do {
                guard let session = try await link.createSession(preset, customCommand: customCommand,
                                                                 directory: directory) else { return }
                dismiss()
                navigation.select(SessionRoute(hostID: link.hostID, session: session))
            } catch HostConnectionError.rejected(let error) where error.code == TetherError.sessionLaunchFailed.wireCode {
                failure = "\(preset.title) couldn't start: check that the folder exists on \(link.name)"
                    + (preset == .shell ? "." : " and that the command is installed there.")
            } catch {
                failure = "Couldn't start the session. Check that \(link.name) is reachable and try again."
            }
        }
    }
}
