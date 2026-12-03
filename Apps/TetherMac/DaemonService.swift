import Foundation
import Security
import ServiceManagement

/// Registration state of the `tetherd` LaunchAgent, as `SMAppService` reports it.
enum DaemonRegistration: Equatable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound

    /// The reason shown under "The Tether host isn't running." (EXPERIENCE.md, empty and error states).
    var reason: String? {
        switch self {
        case .notRegistered: "The host is not registered. Start host registers it."
        case .requiresApproval: "Approve Tether in System Settings → General → Login Items."
        case .notFound: "Tether.app is missing the host's launch agent. Reinstall Tether."
        case .enabled: "launchd has the host enabled, but it is not answering yet."
        }
    }
}

/// Registers and unregisters `tetherd` (AD-3, AD-4). Behind a protocol so the app hosted by XCTest never touches
/// launchd or Login Items.
@MainActor
protocol DaemonControlling: AnyObject {
    var registration: DaemonRegistration { get }
    func register() throws
    func unregister() async throws
    func openLoginItemsSettings()
    /// Whether the bundled `tetherd` differs from the one launchd was last given by `register()`. A rebuilt or
    /// updated app keeps `CFBundleVersion` but changes the binary; launchd then refuses to spawn the new binary under
    /// the old registration (`OS_REASON_CODESIGNING`) until the agent is registered again.
    var bundledBinaryChanged: Bool { get }
    /// Records the bundled `tetherd` as the registered one (after a successful `register()`).
    func recordBundledBinary()
}

/// `SMAppService.agent` for `Contents/Library/LaunchAgents/fr.lauriat.tether.daemon.plist` (BundleProgram
/// `Contents/MacOS/tetherd`, KeepAlive, RunAtLoad). The owner approves it once in Login Items.
@MainActor
final class LaunchAgentDaemon: DaemonControlling {
    nonisolated static let plistName = "fr.lauriat.tether.daemon.plist"
    private let service = SMAppService.agent(plistName: LaunchAgentDaemon.plistName)

    var registration: DaemonRegistration {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        default: .notRegistered
        }
    }

    func register() throws {
        try service.register()
    }

    /// Unloads the agent: launchd sends tetherd SIGTERM and KeepAlive no longer restarts it.
    func unregister() async throws {
        try await service.unregister()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    nonisolated static let registeredBinaryKey = "registeredDaemonCDHash"

    var bundledBinaryChanged: Bool {
        guard let current = Self.bundledCDHash() else { return false }
        return UserDefaults.standard.string(forKey: Self.registeredBinaryKey) != current
    }

    func recordBundledBinary() {
        guard let current = Self.bundledCDHash() else { return }
        UserDefaults.standard.set(current, forKey: Self.registeredBinaryKey)
    }

    /// The code directory hash of `Contents/MacOS/tetherd`: it changes with every build, signed or ad hoc.
    nonisolated static func bundledCDHash(bundle: Bundle = .main) -> String? {
        let url = bundle.bundleURL.appending(path: "Contents/MacOS/tetherd")
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
              let unique = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else { return nil }
        return unique.map { String(format: "%02x", $0) }.joined()
    }
}

/// The stand-in while XCTest hosts the app: never registers anything.
@MainActor
final class InertDaemon: DaemonControlling {
    var registration: DaemonRegistration { .notRegistered }
    func register() throws {}
    func unregister() async throws {}
    func openLoginItemsSettings() {}
    var bundledBinaryChanged: Bool { false }
    func recordBundledBinary() {}
}
