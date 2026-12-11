import Foundation
import TetherCore

/// Where one client app keeps its state: the non-secret files (`hosts.json`, the session cache, the resume metrics)
/// and the two Keychain services (the device identity key, the host pins). One value per app, passed in, so two
/// clients on one Mac never share state:
///
/// - `.shared` is the iPhone/iPad app's storage, unchanged since E02: the App Group container and the
///   `fr.lauriat.tether.identity` / `.hosts` services.
/// - `.remote(applicationSupport:)` is Tether Remote's (epic-remote-mac-client). It runs unsandboxed with no App Group,
///   where `PairedHostStore.defaultDirectory()` falls back to `Application Support/Tether`, tetherd's own
///   `HostStorage` root, and where `fr.lauriat.tether.identity` holds tetherd's host key: Remote uses neither.
public struct ClientStorage: Sendable, Equatable {
    /// The app's own directory for non-secret files.
    public var directory: URL
    /// Keychain service of the device identity key (`DeviceIdentity`).
    public var identityService: String
    /// Keychain service of the host pins, one item per `host_id`.
    public var hostPinService: String
    /// The resume metrics file (`metrics.jsonl`).
    public var metricsURL: URL

    public init(directory: URL, identityService: String, hostPinService: String, metricsURL: URL) {
        self.directory = directory
        self.identityService = identityService
        self.hostPinService = hostPinService
        self.metricsURL = metricsURL
    }

    /// Where `PairedHostStore` keeps `hosts.json`.
    public var hostsDirectory: URL { directory }

    /// Each host's last session list (`sessions-cache.json`), next to `hosts.json`.
    public var sessionCacheURL: URL { HostSessionCache.defaultURL(directory: directory) }

    /// The iPhone/iPad app: the App Group container, the legacy Keychain services, metrics in Documents.
    public static var shared: ClientStorage {
        ClientStorage(directory: PairedHostStore.defaultDirectory(),
                      identityService: KeychainSecretStore.identityService,
                      hostPinService: KeychainSecretStore.hostPinService,
                      metricsURL: ClientMetrics.defaultURL())
    }

    /// Tether Remote's bundle id, which names its directory and its Keychain services.
    public static let remoteBundleID = TetherConstants.bundlePrefix + ".remote"

    /// Tether Remote: `Application Support/fr.lauriat.tether.remote/` for every file, and Keychain services of its
    /// own (`fr.lauriat.tether.remote.identity`, `.hosts`).
    public static func remote(applicationSupport: URL = .applicationSupportDirectory) -> ClientStorage {
        let directory = applicationSupport.appending(path: remoteBundleID, directoryHint: .isDirectory)
        return ClientStorage(directory: directory,
                             identityService: remoteBundleID + ".identity",
                             hostPinService: remoteBundleID + ".hosts",
                             metricsURL: directory.appending(path: "metrics.jsonl"))
    }
}
