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
    /// Listing, loading, notices and failures (TetherUI, shared with Tether Remote).
    @State private var browser: FolderBrowserModel

    init(link: RemoteHostLink, start: String?, pick: @escaping (String) -> Void) {
        self.link = link
        self.start = start
        self.pick = pick
        _browser = State(initialValue: FolderBrowserModel(host: link))
    }

    var body: some View {
        List {
            if let listing = browser.listing {
                Section {
                    if let parent = listing.parent {
                        Button { load(parent) } label: {
                            Label("Up to \(FolderBrowserModel.lastComponent(parent))", systemImage: "arrow.turn.left.up")
                        }
                    }
                    ForEach(browser.visibleFolders, id: \.self) { name in
                        Button { load(FolderBrowserModel.join(listing.path, name)) } label: {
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
                    if browser.visibleFolders.isEmpty {
                        Text("No folders here.")
                    } else if listing.truncated {
                        Text("Showing the first \(listing.folders.count) folders.")
                    }
                }
            }
            if let notice = browser.notice {
                Text(notice).foregroundStyle(.secondary).font(.callout)
            }
            if let failure = browser.failure {
                Text(failure).foregroundStyle(.red).font(.callout)
            }
        }
        .overlay {
            if browser.loading {
                ProgressView()
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("Loading folders")
            }
        }
        .disabled(browser.loading)
        .navigationTitle(browser.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { load(nil) } label: { Image(systemName: "house") }
                    .accessibilityLabel("Home folder")
                    .disabled(browser.loading)
                Toggle(isOn: $browser.showHidden) { Image(systemName: browser.showHidden ? "eye" : "eye.slash") }
                    .toggleStyle(.button)
                    .accessibilityLabel("Show hidden folders")
            }
            ToolbarItem(placement: .bottomBar) {
                Button("Use This Folder") {
                    guard let listing = browser.listing else { return }
                    pick(listing.path)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(browser.listing == nil || browser.loading)
            }
        }
        .task { if browser.listing == nil { load(start) } }
    }

    private func load(_ path: String?) {
        browser.open(path)
    }
}
