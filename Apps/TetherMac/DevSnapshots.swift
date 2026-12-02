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

    /// `name.png` for the first visible titled window and `name-sheet.png` for a sheet on it, drawn by the app itself
    /// (the DEBUG driver's `snapshot NAME`, for e2es that run without a Screen Recording grant).
    static func write(named name: String, to directory: String) {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The largest normal window: the menu bar extra's own small windows are titled too.
        let windows = NSApp.windows.filter { $0.isVisible && !$0.isSheet && $0.level == .normal }
        guard let window = windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
        else { return }
        render(window, to: folder.appending(path: "\(name).png"))
        if let sheet = window.attachedSheet { render(sheet, to: folder.appending(path: "\(name)-sheet.png")) }
    }

    private static func render(_ window: NSWindow, to url: URL) {
        // Pending SwiftUI updates are drawn first, so the picture is the state the app reports.
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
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
