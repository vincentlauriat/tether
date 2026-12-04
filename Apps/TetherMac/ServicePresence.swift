import AppKit
import Observation
import ServiceManagement

/// What `DockPresence` needs to know about one window.
struct DockWindowTraits: Equatable {
    /// Panels (the menu bar extra's window, popovers) never call for a Dock icon.
    var isPanel: Bool
    var isTitled: Bool
    var isVisible: Bool
    var isMiniaturized: Bool
}

/// Tether lives in the menu bar (`LSUIElement`). The Dock icon, the app menu and ⌘-Tab appear only while one of its
/// windows is open (cockpit, terminal, Settings, New Session…), and leave when the last one closes. A minimized
/// window keeps the icon: the Dock is how it comes back.
@MainActor
final class DockPresence {
    private var observers: [NSObjectProtocol] = []
    private var pending = false

    /// `appHidden` (⌘H) hides every window: the Dock icon stays, it is how they come back.
    static func wantsDock(_ windows: [DockWindowTraits], appHidden: Bool = false) -> Bool {
        windows.contains { !$0.isPanel && $0.isTitled && ($0.isVisible || $0.isMiniaturized || appHidden) }
    }

    func start() {
        guard observers.isEmpty else { return }
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
            NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
            NSApplication.didHideNotification, NSApplication.didUnhideNotification,
        ]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.scheduleUpdate() }
            })
        }
        scheduleUpdate()
    }

    /// On the next turn of the run loop, so a closing window has left the screen.
    private func scheduleUpdate() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.pending = false
                self?.update()
            }
        }
    }

    private func update() {
        let traits = NSApp.windows.map {
            DockWindowTraits(isPanel: $0 is NSPanel, isTitled: $0.styleMask.contains(.titled),
                             isVisible: $0.isVisible, isMiniaturized: $0.isMiniaturized)
        }
        let policy: NSApplication.ActivationPolicy = Self.wantsDock(traits, appHidden: NSApp.isHidden) ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Back to .regular, the menu bar shows the app menu only once the app is activated again.
        if policy == .regular { NSApp.activate() }
    }
}

/// Opens Tether.app at login (`SMAppService.mainApp`), so the menu bar icon is there after a restart. tetherd has
/// its own launch agent and runs at login either way (AD-3).
@MainActor
protocol LoginItemControlling: AnyObject {
    var isEnabled: Bool { get }
    var requiresApproval: Bool { get }
    func register() throws
    func unregister() throws
}

@MainActor
final class MainAppLoginItem: LoginItemControlling {
    var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    var requiresApproval: Bool { SMAppService.mainApp.status == .requiresApproval }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

@MainActor
final class InertLoginItem: LoginItemControlling {
    var isEnabled = false
    var requiresApproval: Bool { false }
    func register() throws { isEnabled = true }
    func unregister() throws { isEnabled = false }
}

/// Settings → General → "Open Tether at login". Turned on once, at the first launch from an Applications folder: a
/// build run from DerivedData or a disk image must not land in Login Items.
@MainActor @Observable
final class LoginItemModel {
    nonisolated static let offeredKey = "loginItemOffered"

    @ObservationIgnored private let item: any LoginItemControlling
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let bundleURL: URL
    private(set) var isEnabled = false
    private(set) var requiresApproval = false
    private(set) var errorMessage: String?

    init(item: any LoginItemControlling, defaults: UserDefaults = .standard, bundleURL: URL = Bundle.main.bundleURL) {
        self.item = item
        self.defaults = defaults
        self.bundleURL = bundleURL
        refresh()
    }

    /// Whether the app runs from /Applications or ~/Applications.
    var isInstalled: Bool {
        let path = bundleURL.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications").path
        return path.hasPrefix("/Applications/") || path.hasPrefix(home + "/")
    }

    func refresh() {
        isEnabled = item.isEnabled
        requiresApproval = item.requiresApproval
    }

    /// The first launch from Applications opens Tether at login from then on; the owner can turn it off.
    func registerOnFirstInstalledLaunch() {
        guard isInstalled, !defaults.bool(forKey: Self.offeredKey) else { return }
        setEnabled(true)
        // Marked done only once it worked, so a failed registration is tried again at the next launch.
        if errorMessage == nil { defaults.set(true, forKey: Self.offeredKey) }
    }

    func setEnabled(_ enabled: Bool) {
        errorMessage = nil
        do {
            if enabled { try item.register() } else { try item.unregister() }
        } catch {
            errorMessage = "Could not \(enabled ? "add Tether to" : "remove Tether from") Login Items: "
                + error.localizedDescription
        }
        refresh()
    }
}
