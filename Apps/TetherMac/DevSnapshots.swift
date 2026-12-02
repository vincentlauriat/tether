import AppKit
import TetherCore
import TetherUI

/// `-TetherSnapshotDir DIR` (with `-TetherOpenOnLaunch`): writes a PNG of each open window, drawn by the app
/// itself (`cacheDisplay`), for documentation screenshots without a Screen Recording grant. SwiftTerm's grid
/// renders into layer contents that `cacheDisplay` does not capture, so terminal windows still need
/// `screencapture -l` on an unlocked display.
@MainActor
enum DevSnapshots {
    static func write(to directory: String, suffix: String = "") {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for window in NSApp.windows where window.isVisible && !window.title.isEmpty {
            guard let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { continue }
            let name = window.title.lowercased().replacingOccurrences(of: " ", with: "-")
            try? png.write(to: folder.appending(path: "\(name)\(suffix).png"))
        }
    }

    /// The cockpit's rows as text ("Section<TAB>name<TAB>status") and the menu bar panel's session names, next to the
    /// PNGs: the e2e checks the order the app actually shows.
    static func writeCockpitOrder(_ lists: TetherUI.CockpitLists, menu: [SessionInfo], to directory: String,
                                  suffix: String = "") {
        let rows = lists.active.map { "Sessions\t\($0.name ?? "")\t\(SessionStatus.of($0).label)" }
            + lists.finished.map { "Finished\t\($0.name ?? "")\t\(SessionStatus.of($0).label)" }
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data((rows.joined(separator: "\n") + "\n").utf8)
            .write(to: folder.appending(path: "cockpit-order\(suffix).txt"))
        try? Data((menu.map { $0.name ?? "" }.joined(separator: "\n") + "\n").utf8)
            .write(to: folder.appending(path: "menu-order\(suffix).txt"))
    }
}
