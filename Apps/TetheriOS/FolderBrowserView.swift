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
            if let failure {
                Text(failure).foregroundStyle(.red).font(.callout)
            }
        }
        .overlay {
            if loading && listing == nil { ProgressView() }
        }
        .disabled(loading)
        .navigationTitle(listing.map { Self.lastComponent($0.path) } ?? "Folders")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { load(nil) } label: { Image(systemName: "house") }
                    .accessibilityLabel("Home folder")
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
        loading = true
        failure = nil
        Task {
            defer { loading = false }
            do {
                listing = try await link.listFolders(path)
            } catch HostConnectionError.rejected(let error) where error.code == TetherError.folderUnreadable.wireCode {
                // A typed folder that is not there yet: start from home rather than an empty screen.
                if listing == nil, path != nil, let home = try? await link.listFolders(nil) {
                    listing = home
                    return
                }
                failure = "Tether can't open this folder on \(link.name)."
            } catch {
                failure = "Couldn't list folders. Check that \(link.name) is reachable and try again."
            }
        }
    }

    static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    static func lastComponent(_ path: String) -> String {
        path == "/" ? "/" : String(path.split(separator: "/").last ?? "/")
    }
}
