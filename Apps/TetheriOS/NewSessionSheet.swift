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
                    if link.canListFolders {
                        NavigationLink {
                            FolderBrowserView(link: link, start: directory.isEmpty ? nil : directory) { directory = $0 }
                        } label: {
                            Label("Browse…", systemImage: "folder")
                        }
                    }
                } header: {
                    Text("Folder on \(link.name)")
                } footer: {
                    Text(link.canListFolders
                         ? "Browse the folders on \(link.name), or type a full path or ~/…. Empty starts in your home folder."
                         : "A full path, or ~/ for your home folder. Leave it empty to start in your home folder.")
                }
                if let failure {
                    Text(failure).foregroundStyle(.red).font(.callout)
                }
            }
            .interactiveDismissDisabled(starting)
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Once Start is sent the host creates the session: no Cancel that would leave it opening anyway.
                    Button("Cancel") { dismiss() }.disabled(starting)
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
                // The login shell always starts; a missing program shows in the terminal (exit 127). This is the folder.
                failure = "\(preset.title) couldn't start: check that the folder exists on \(link.name)."
            } catch {
                failure = "Couldn't start the session. Check that \(link.name) is reachable and try again."
            }
        }
    }
}

/// The host a New Session sheet is for (one sheet per window).
@MainActor
struct NewSessionTarget: Identifiable {
    let link: RemoteHostLink
    let id: String

    init(link: RemoteHostLink) {
        self.link = link
        id = link.hostID
    }
}

extension View {
    /// Presents New Session for `target`'s host, from the window rather than a list section.
    func newSessionSheet(_ target: Binding<NewSessionTarget?>, navigation: WindowNavigation) -> some View {
        sheet(item: target) { target in
            NewSessionSheet(link: target.link, navigation: navigation)
        }
    }
}
