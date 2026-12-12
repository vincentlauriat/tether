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
    /// The form and its sentences (TetherUI, shared with Tether Remote).
    @State private var form = NewSessionModel()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Command", selection: $form.preset) {
                        ForEach(SessionPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    if form.preset == .custom {
                        TextField("Command", text: $form.customCommand, prompt: Text("npm run dev"))
                            .font(.system(.body, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                Section {
                    TextField("Folder", text: $form.directory, prompt: Text("Home folder"))
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if link.canListFolders {
                        NavigationLink {
                            FolderBrowserView(link: link, start: form.directory.isEmpty ? nil : form.directory) { form.directory = $0 }
                        } label: {
                            Label("Browse…", systemImage: "folder")
                        }
                    }
                } header: {
                    Text(form.folderHeader(on: link))
                } footer: {
                    Text(form.folderFooter(on: link))
                }
                if let failure = form.failure {
                    Text(failure).foregroundStyle(.red).font(.callout)
                }
            }
            .interactiveDismissDisabled(form.starting)
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Once Start is sent the host creates the session: no Cancel that would leave it opening anyway.
                    Button("Cancel") { dismiss() }.disabled(form.starting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start", action: start).disabled(!form.canStart(on: link))
                }
            }
        }
    }

    private func start() {
        let started = form.begin(on: link)
        Task {
            guard let session = await started.value else { return }
            dismiss()
            navigation.select(SessionRoute(hostID: link.hostID, session: session))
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
