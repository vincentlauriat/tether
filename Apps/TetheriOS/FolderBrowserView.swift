import SwiftUI
import TetherClient
import TetherCore
import TetherUI

/// Picks a New Session's working directory by browsing the host's folders (`FolderList`), instead of typing a path.
/// One screen: tap a folder to go in, the top row goes up, Use This Folder hands the path back.
struct FolderBrowserView: View {
    let link: RemoteHostLink
    /// Where browsing starts: the typed folder, or the home folder when empty.
    let start: String?
    let pick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var listing: FolderListing?
    @State private var loading = false
    @State private var failure: String?
    @State private var showHidden = false
    /// Bumped by each load: only the latest one may show its answer (a slow folder must not land after Home).
    @State private var generation = 0
    /// A typed folder that could not be opened, shown above home instead.
    @State private var notice: String?

    private var visibleFolders: [String] {
        guard let listing else { return [] }
        return showHidden ? listing.folders : listing.folders.filter { !$0.hasPrefix(".") }
    }

    var body: some View {
        List {
            if let listing {
                Section {
                    if let parent = listing.parent {
                        Button { load(parent) } label: {
                            Label("Up to \(Self.lastComponent(parent))", systemImage: "arrow.turn.left.up")
                        }
                    }
                    ForEach(visibleFolders, id: \.self) { name in
                        Button { load(Self.join(listing.path, name)) } label: {
                            Label(name, systemImage: "folder")
                                .foregroundStyle(.primary)
                        }
                    }
                } header: {
                    Text(listing.path)
                        .font(.system(.footnote, design: .monospaced))
                        .textCase(nil)
                        .lineLimit(2)
                        .truncationMode(.head)
                } footer: {
                    if visibleFolders.isEmpty {
                        Text("No folders here.")
                    } else if listing.truncated {
                        Text("Showing the first \(listing.folders.count) folders.")
                    }
                }
            }
            if let notice {
                Text(notice).foregroundStyle(.secondary).font(.callout)
            }
            if let failure {
                Text(failure).foregroundStyle(.red).font(.callout)
            }
        }
        .overlay {
            if loading {
                ProgressView()
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("Loading folders")
            }
        }
        .disabled(loading)
        .navigationTitle(listing.map { Self.lastComponent($0.path) } ?? "Folders")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { load(nil) } label: { Image(systemName: "house") }
                    .accessibilityLabel("Home folder")
                    .disabled(loading)
                Toggle(isOn: $showHidden) { Image(systemName: showHidden ? "eye" : "eye.slash") }
                    .toggleStyle(.button)
                    .accessibilityLabel("Show hidden folders")
            }
            ToolbarItem(placement: .bottomBar) {
                Button("Use This Folder") {
                    guard let listing else { return }
                    pick(listing.path)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(listing == nil || loading)
            }
        }
        .task { if listing == nil { load(start) } }
    }

    private func load(_ path: String?) {
        generation += 1
        let current = generation
        loading = true
        failure = nil
        Task {
            let answer: FolderListing?
            var problem: String?
            var note: String?
            do {
                answer = try await link.listFolders(path)
            } catch HostConnectionError.rejected(let error) where error.code == TetherError.folderUnreadable.wireCode {
                // A typed folder that is missing or unreadable: show home rather than an empty screen, and say why.
                if listing == nil, let path, let home = try? await link.listFolders(nil) {
                    answer = home
                    note = "Couldn't open \(path) on \(link.name); showing the home folder."
                } else {
                    answer = nil
                    problem = "Tether can't open this folder on \(link.name)."
                }
            } catch {
                answer = nil
                problem = "Couldn't list folders. Check that \(link.name) is reachable and try again."
            }
            guard current == generation else { return }
            if let answer { listing = answer }
            failure = problem
            notice = note
            loading = false
        }
    }

    static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    static func lastComponent(_ path: String) -> String {
        path == "/" ? "/" : String(path.split(separator: "/").last ?? "/")
    }
}
