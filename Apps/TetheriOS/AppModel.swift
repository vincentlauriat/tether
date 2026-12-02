import AVFoundation
import LocalAuthentication
import Observation
import SwiftUI
import TetherClient
import TetherTransport
import TetherUI
import UIKit

/// The app's state: the device identity, the paired hosts, the pairing flow and the Face ID gate.
@MainActor @Observable
final class AppModel {
    /// Set when the device identity could not be read or created (the Keychain refused): nothing else works.
    let startupError: String?
    let deviceID: String
    let pairing: DevicePairingModel?
    let hosts: PairedHostsModel?
    let lock: AppLockModel
    /// Bonjour services of paired Macs (foreground only, AD-5).
    let discovery: HostDiscovery
    /// The pairing flow is on screen as a sheet (Settings → Add Mac, or Pair again).
    var isAddingHost = false
    /// The Sessions stack (the open terminal).
    var sessionsPath: [SessionRoute] = []
    #if DEBUG
    /// The terminal e2e's script (DEBUG builds only; see `DebugTerminal`).
    var debugScript: DebugTerminal.Script?
    #endif

    /// "iPhone" or "iPad", for "This {device} was removed from {host}."
    let deviceKind = UIDevice.current.model

    init(identity: Result<TLSIdentity, TLSIdentityError>, store: PairedHostStore, defaults: UserDefaults) {
        let discovery = HostDiscovery()
        self.discovery = discovery
        lock = AppLockModel(defaults: defaults, authenticate: { await AppModel.authenticateOwner() })
        switch identity {
        case .success(let identity):
            startupError = nil
            deviceID = identity.id
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            let service = DevicePairing(identity: identity, store: store, deviceName: UIDevice.current.name)
            let pairing = DevicePairingModel(service: service, camera: SystemCamera())
            let hosts = PairedHostsModel(directory: store,
                                         connector: RemoteHostConnector(identity: identity, pins: store,
                                                                        appVersion: version, discovery: discovery))
            self.pairing = pairing
            self.hosts = hosts
            // The new host joins the list on "Continue" (`finishPairing`), so "Paired with {host}" stays on screen.
            hosts.reload()
        case .failure:
            startupError = "Tether couldn't create its identity in the Keychain on this device."
            deviceID = ""
            pairing = nil
            hosts = nil
        }
    }

    /// The real stores: the device key and host pins in the Keychain, the host cache in the App Group container.
    static func live() -> AppModel {
        let identity = Result { () throws(TLSIdentityError) -> TLSIdentity in
            try DeviceIdentity.loadOrCreate(store: KeychainSecretStore(service: KeychainSecretStore.identityService))
        }
        let store = PairedHostStore(secrets: KeychainSecretStore(service: KeychainSecretStore.hostPinService),
                                    directory: PairedHostStore.defaultDirectory())
        let defaults = UserDefaults(suiteName: PairedHostStore.appGroup) ?? .standard
        return AppModel(identity: identity, store: store, defaults: defaults)
    }

    /// Back in the foreground: Face ID first if required (connections run behind the cover), then dial the hosts.
    func becameActive() async {
        if let hosts {
            discovery.start(paired: Set(hosts.rows.filter { $0.status != .revoked }.map(\.id)))
        }
        async let unlock: Void = lock.didBecomeActive()
        async let connect: Void = hosts?.connectAll() ?? ()
        _ = await (unlock, connect)
    }

    /// AD-5: a backgrounded client holds no connection and does not reconnect.
    func enteredBackground() async {
        lock.didEnterBackground()
        discovery.stop()
        await hosts?.disconnectAll()
    }

    /// "Pair again" on the revoked screen: forget that host, then scan a new code.
    func pairAgain(_ host: PairedHost) async {
        await hosts?.remove(host.hostID)
        pairing?.reset()
        // With no host left the full-screen welcome is the pairing flow; otherwise it comes up as a sheet.
        isAddingHost = hosts?.isEmpty == false
    }

    /// The pairing flow finished ("Continue" on "Paired with {host}"): back to the hosts, dialling the new one.
    func finishPairing() async {
        isAddingHost = false
        pairing?.reset()
        await hosts?.connectAll()
    }

    private static func authenticateOwner() async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open Tether")
        } catch {
            return false
        }
    }
}

/// The camera permission through AVFoundation; the prompt appears only when `request()` runs (on Scan).
struct SystemCamera: CameraAccess {
    func status() -> CameraPermission {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: .authorized
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    func request() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }
}
