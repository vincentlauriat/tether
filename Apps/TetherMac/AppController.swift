import AppKit
import Foundation
import Observation
import TetherCore
import TetherUI

/// Composition of the Mac app (story 1.6): the daemon registration, the link to tetherd and the menu model.
/// The app holds no session state; tetherd does (AD-3).
@MainActor @Observable
final class AppController {
    static let isHostedByTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// `CFBundleVersion` of this app, compared with `Welcome.host_version` (AD-4).
    static var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    let model = HostMenuModel()
    @ObservationIgnored let daemon: any DaemonControlling
    @ObservationIgnored private(set) var link: HostLink?
    /// Set when this app's build differs from the daemon's while sessions run.
    private(set) var pendingUpdate: HostUpdateDecision = .upToDate
    /// The last registration or quit failure, shown in the menu.
    var lastError: String?
    /// One silent re-registration per launch at most, so a version that never matches cannot loop.
    @ObservationIgnored private var restartedSilently = false

    init(daemon: (any DaemonControlling)? = nil) {
        self.daemon = daemon ?? (Self.isHostedByTests ? InertDaemon() : LaunchAgentDaemon())
    }

    /// First launch registers the agent; then the link dials the socket and retries while the host is down.
    func launch() {
        guard !Self.isHostedByTests, link == nil else { return }
        if daemon.registration == .notRegistered {
            registerHost()
        }
        let link = HostLink(model: model, appVersion: Self.appBuild) { [weak self] in
            self?.daemon.registration.reason
        }
        link.onConnected = { [weak self] model in self?.connected(model) }
        self.link = link
        link.start()
    }

    private func connected(_ model: HostMenuModel) {
        let decision = model.updateDecision(appVersion: Self.appBuild)
        switch decision {
        case .upToDate:
            pendingUpdate = .upToDate
        case .reregisterSilently:
            pendingUpdate = .upToDate
            guard !restartedSilently else { return }
            restartedSilently = true
            Task { await restartHost() }
        case .offerRestart:
            pendingUpdate = decision
        }
    }

    // MARK: - Actions

    /// Start host: registers the agent, or sends the owner to Login Items when approval is pending.
    func registerHost() {
        do {
            try daemon.register()
            lastError = nil
        } catch {
            lastError = "Couldn't start the host: \(error.localizedDescription)"
        }
        if daemon.registration == .requiresApproval {
            daemon.openLoginItemsSettings()
        }
        link?.reconnect()
    }

    /// Unregister → register: the new build's tetherd replaces the old one (sessions end, AD-4).
    func restartHost() async {
        do {
            try await daemon.unregister()
            try daemon.register()
            pendingUpdate = .upToDate
            lastError = nil
        } catch {
            lastError = "Couldn't restart the host: \(error.localizedDescription)"
        }
        link?.reconnect()
    }

    /// Quit Host: unregisters the agent so KeepAlive does not bring it back.
    func quitHost() async {
        do {
            try await daemon.unregister()
            lastError = nil
        } catch {
            lastError = "Couldn't quit the host: \(error.localizedDescription)"
        }
        link?.reconnect()
    }

    func createSession(_ preset: SessionPreset, customCommand: String, directory: URL?) async throws {
        guard let link, let argv = preset.argv(customCommand: customCommand) else { return }
        _ = try await link.createSession(argv: argv, cwd: directory?.path(percentEncoded: false),
                                         name: preset.sessionName(customCommand: customCommand))
    }

    // MARK: - Confirmations

    /// Quit Host confirms when live sessions exist (EXPERIENCE.md#mac); returns whether to go ahead.
    func confirmQuit() -> Bool {
        guard let message = model.quitConfirmation else { return true }
        return confirm(title: "Quit the Tether host?", message: message, action: "Quit Host")
    }

    func confirmRestart() -> Bool {
        guard let title = pendingUpdate.restartTitle else { return true }
        return confirm(title: title + "?", message: "A newer Tether is installed. Restarting the host ends them.",
                       action: "Restart Host")
    }

    private func confirm(title: String, message: String, action: String) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
