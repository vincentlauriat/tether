import SwiftUI
import TetherCore
import TetherUI

/// New Session on a host (the sidebar's + or ⌘N; epic-remote-mac-client story 2): the presets and an optional
/// folder, typed or browsed on the host when it lists `folder.list`. The form, its gates and its sentences are
/// TetherUI's `NewSessionModel`, the same as on iOS; once the host started it, the session opens.
struct NewSessionView: View {
    let link: RemoteHostLink
    let opened: (SessionInfo) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var form = NewSessionModel()
    @State private var browsing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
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
                            .autocorrectionDisabled()
                    }
                }
                Section {
                    HStack {
                        TextField("Folder", text: $form.directory, prompt: Text("Home folder"))
                            .font(.system(.body, design: .monospaced))
                            .autocorrectionDisabled()
                        if link.canListFolders {
                            Button("Browse…") { browsing = true }
                        }
                    }
                } header: {
                    Text(form.folderHeader(on: link))
                } footer: {
                    Text(form.folderFooter(on: link))
                        .foregroundStyle(.secondary)
                }
                if let failure = form.failure {
                    Text(failure)
                        .foregroundStyle(SessionStatus.Tone.error.color)
                        .font(.callout)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                // Once Start is sent the host creates the session: no Cancel that would leave it opening anyway.
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(form.starting)
                Button("Start", action: start)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!form.canStart(on: link))
            }
            .padding([.horizontal, .bottom], 16)
        }
        .frame(width: 460)
        .navigationTitle("New Session")
        .interactiveDismissDisabled(form.starting)
        .sheet(isPresented: $browsing) {
            FolderBrowserSheet(link: link, start: form.directory.isEmpty ? nil : form.directory) {
                form.directory = $0
            }
        }
    }

    private func start() {
        let started = form.begin(on: link)
        Task {
            guard let session = await started.value else { return }
            dismiss()
            opened(session)
        }
    }
}

/// Browses the host's folders (`FolderList`) for New Session: double-click or Open goes into a folder, Up to the
/// parent, Use This Folder hands the path back. Loading, the home fallback and the sentences are TetherUI's
/// `FolderBrowserModel`.
struct FolderBrowserSheet: View {
    let start: String?
    let pick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var browser: FolderBrowserModel
    @State private var selected: String?

    init(link: RemoteHostLink, start: String?, pick: @escaping (String) -> Void) {
        self.start = start
        self.pick = pick
        _browser = State(initialValue: FolderBrowserModel(host: link))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("Up", systemImage: "arrow.turn.left.up") {
                    if let parent = browser.listing?.parent { load(parent) }
                }
                .disabled(browser.listing?.parent == nil || browser.loading)
                Button("Home folder", systemImage: "house") { load(nil) }
                    .labelStyle(.iconOnly)
                    .disabled(browser.loading)
                Text(verbatim: browser.listing?.path ?? "")
                    .font(.system(.footnote, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                Toggle("Show hidden folders", isOn: $browser.showHidden)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
            }
            List(selection: $selected) {
                ForEach(browser.visibleFolders, id: \.self) { name in
                    Label {
                        Text(verbatim: name)
                    } icon: {
                        Image(systemName: "folder")
                    }
                    .tag(name)
                }
            }
            .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { names in
                if let name = names.first, let path = browser.listing?.path {
                    load(FolderBrowserModel.join(path, name))
                }
            }
            .overlay {
                if browser.loading {
                    ProgressView().accessibilityLabel("Loading folders")
                } else if browser.listing != nil, browser.visibleFolders.isEmpty {
                    Text("No folders here.").foregroundStyle(.secondary)
                }
            }
            if let listing = browser.listing, listing.truncated {
                Text("Showing the first \(listing.folders.count) folders.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let notice = browser.notice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            }
            if let failure = browser.failure {
                Text(failure).font(.callout).foregroundStyle(SessionStatus.Tone.error.color)
            }
            HStack {
                Button("Open") {
                    if let name = selected, let path = browser.listing?.path {
                        load(FolderBrowserModel.join(path, name))
                    }
                }
                .disabled(selected == nil || browser.loading)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Use This Folder") {
                    guard let listing = browser.listing else { return }
                    pick(listing.path)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(browser.listing == nil || browser.loading)
            }
        }
        .padding(16)
        .frame(width: 480, height: 420)
        .task { if browser.listing == nil { load(start) } }
    }

    private func load(_ path: String?) {
        selected = nil
        browser.open(path)
    }
}
