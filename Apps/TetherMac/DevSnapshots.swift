import AppKit

/// `-TetherSnapshotDir DIR` (with `-TetherOpenOnLaunch`): writes a PNG of each open window, drawn by the app
/// itself (`cacheDisplay`), for documentation screenshots without a Screen Recording grant. SwiftTerm's grid
/// renders into layer contents that `cacheDisplay` does not capture, so terminal windows still need
/// `screencapture -l` on an unlocked display.
@MainActor
enum DevSnapshots {
    static func write(to directory: String) {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for window in NSApp.windows where window.isVisible && !window.title.isEmpty {
            guard let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { continue }
            let name = window.title.lowercased().replacingOccurrences(of: " ", with: "-")
            try? png.write(to: folder.appending(path: "\(name).png"))
        }
    }
}
