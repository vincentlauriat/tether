import Foundation
import Synchronization
import Testing
import TetherClient
@testable import TetherUI

private final class FakeCamera: CameraAccess {
    let current: Mutex<CameraPermission>
    let grant: Bool
    let requests = Mutex(0)

    init(_ status: CameraPermission, grant: Bool = true) {
        current = Mutex(status)
        self.grant = grant
    }

    func status() -> CameraPermission { current.withLock { $0 } }

    func request() async -> Bool {
        requests.withLock { $0 += 1 }
        current.withLock { $0 = grant ? .authorized : .denied }
        return grant
    }
}

private struct FakePairing: DevicePairingService {
    let result: Result<PairedHost, PairingFailure>

    func pairDevice(uri: String) async throws(PairingFailure) -> PairedHost {
        try result.get()
    }
}

private let studio = PairedHost(hostID: "h1", name: "Studio", addresses: ["127.0.0.1"], port: 7341, pairedAt: 1)

@MainActor @Suite struct DevicePairingModelTests {
    @Test func theCameraIsAskedOnlyWhenScanIsTapped() async {
        let camera = FakeCamera(.notDetermined)
        let model = DevicePairingModel(service: FakePairing(result: .success(studio)), camera: camera)
        #expect(model.phase == .welcome)
        #expect(camera.requests.withLock { $0 } == 0, "no prompt at launch")
        await model.scanTapped()
        #expect(camera.requests.withLock { $0 } == 1)
        #expect(model.phase == .scanning)
    }

    @Test func aDeniedCameraExplainsAndLinksToSettings() async {
        for camera in [FakeCamera(.denied), FakeCamera(.notDetermined, grant: false)] {
            let model = DevicePairingModel(service: FakePairing(result: .success(studio)), camera: camera)
            await model.scanTapped()
            #expect(model.phase == .cameraDenied)
        }
        #expect(DevicePairingModel.cameraDeniedText.contains("Settings"))
    }

    @Test func aScanPairsAndReportsTheHost() async {
        let model = DevicePairingModel(service: FakePairing(result: .success(studio)), camera: FakeCamera(.authorized))
        var reported: [PairedHost] = []
        model.onPaired = { reported.append($0) }
        await model.scanTapped()
        await model.scanned("tether://pair?…")
        #expect(model.phase == .paired(studio))
        #expect(reported == [studio])
        #expect(DevicePairingModel.pairedText(studio) == "Paired with Studio")
        await model.scanned("again")
        #expect(reported.count == 1, "a second read after success is ignored")
    }

    @Test func aFailureShowsOneSentence() async {
        let model = DevicePairingModel(service: FakePairing(result: .failure(.expired)), camera: FakeCamera(.authorized))
        await model.scanned("x")
        #expect(model.phase == .failed("This code expired. Show a new one on your Mac."))
        model.reset()
        #expect(model.phase == .welcome)
    }

    @Test func everyFailureHasASingleSentence() {
        let all: [PairingFailure] = [.notPairingCode, .unsupportedVersion, .expired, .alreadyUsed, .noLiveCode,
                                     .refused, .unreachable, .unexpectedAnswer, .storage]
        for failure in all {
            #expect(failure.sentence.hasSuffix("."))
            #expect(!failure.sentence.contains("otp"))
        }
        #expect(Set(all.map(\.sentence)).count == all.count)
    }

    @Test func theWelcomeStringsMatchTheUXSpec() {
        #expect(DevicePairingModel.title == "Pair with your Mac")
        #expect(DevicePairingModel.scanButton == "Scan code on your Mac")
        #expect(DevicePairingModel.footnote == "Tether connects directly. No account, no cloud.")
    }
}

private final class FakeDirectory: PairedHostDirectory {
    let stored: Mutex<[PairedHost]>

    init(_ hosts: [PairedHost]) { stored = Mutex(hosts) }

    func pairedHosts() throws -> [PairedHost] { stored.withLock { $0 } }

    func removeHost(_ hostID: String) throws { stored.withLock { $0.removeAll { $0.hostID == hostID } } }

    func markRevoked(_ hostID: String, _ revoked: Bool) throws {
        stored.withLock { hosts in
            for index in hosts.indices where hosts[index].hostID == hostID { hosts[index].revoked = revoked }
        }
    }

    /// What `RemoteHostConnector` does with a `Welcome.host_name` (through `PairedHostStore.rename`).
    func rename(_ hostID: String, to name: String) {
        stored.withLock { hosts in
            for index in hosts.indices where hosts[index].hostID == hostID { hosts[index].name = name }
        }
    }
}

private actor FakeConnector: HostConnector {
    let outcomes: [String: HostStatus]
    private(set) var dialled: [String] = []
    private(set) var disconnected: [String] = []

    init(_ outcomes: [String: HostStatus]) { self.outcomes = outcomes }

    func connect(_ host: PairedHost) async -> HostStatus {
        dialled.append(host.hostID)
        return outcomes[host.hostID] ?? .offline
    }

    func disconnect(_ hostID: String) async { disconnected.append(hostID) }
}

/// Connects and stores the host's new name, as `RemoteHostConnector` does with `Welcome.host_name`.
private struct RenamingConnector: HostConnector {
    let directory: FakeDirectory
    let name: String

    func connect(_ host: PairedHost) async -> HostStatus {
        directory.rename(host.hostID, to: name)
        return .connected(sessions: 0)
    }

    func disconnect(_ hostID: String) async {}
}

@MainActor @Suite struct PairedHostsModelTests {
    let laptop = PairedHost(hostID: "h2", name: "Laptop", addresses: ["127.0.0.1"], port: 7341, pairedAt: 2)

    @Test func aRefusingHostBecomesRevokedAndIsNotDialledAgain() async throws {
        let directory = FakeDirectory([studio, laptop])
        let connector = FakeConnector(["h1": .connected(sessions: 3), "h2": .revoked])
        let model = PairedHostsModel(directory: directory, connector: connector)
        await model.connectAll()
        #expect(model.rows.map(\.status) == [.connected(sessions: 3), .revoked])
        #expect(model.revokedHost?.hostID == "h2")
        #expect(try directory.pairedHosts().last?.revoked == true, "kept across launches")
        #expect(PairedHostsModel.revokedText(device: "iPhone", host: laptop) == "This iPhone was removed from Laptop.")

        await model.connectAll()
        #expect(await connector.dialled == ["h1", "h2", "h1"], "the revoked host is not retried")
    }

    @Test func aNameTheHostsWelcomeChangedShowsAfterConnecting() async throws {
        let directory = FakeDirectory([studio])
        let connector = RenamingConnector(directory: directory, name: "Office Mac")
        let model = PairedHostsModel(directory: directory, connector: connector)
        model.reload()
        #expect(model.rows.map(\.host.name) == [studio.name])
        await model.connectAll()
        #expect(model.rows.map(\.host.name) == ["Office Mac"])
        #expect(model.rows.map(\.status) == [.connected(sessions: 0)])
    }

    @Test func removingOneHostKeepsTheOther() async throws {
        let directory = FakeDirectory([studio, laptop])
        let connector = FakeConnector(["h1": .offline, "h2": .offline])
        let model = PairedHostsModel(directory: directory, connector: connector)
        model.reload()
        await model.remove("h1")
        #expect(model.rows.map(\.id) == ["h2"])
        #expect(await connector.disconnected == ["h1"])
        #expect(try directory.pairedHosts() == [laptop])
    }
}

@MainActor @Suite struct AppLockModelTests {
    func defaults() -> UserDefaults {
        let name = "tether-lock-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func offByDefaultNothingIsHidden() async {
        let model = AppLockModel(defaults: defaults()) { false }
        #expect(!model.requireFaceID)
        #expect(!model.locked)
        model.didEnterBackground()
        #expect(!model.locked)
    }

    @Test func whenRequiredTheForegroundStaysCoveredUntilFaceIDSucceeds() async {
        let store = defaults()
        let answers = Mutex([false, true])
        let model = AppLockModel(defaults: store) { answers.withLock { $0.removeFirst() } }
        model.requireFaceID = true
        model.didEnterBackground()
        #expect(model.locked)
        await model.didBecomeActive()
        #expect(model.locked, "a failed Face ID keeps the cover")
        await model.didBecomeActive()
        #expect(!model.locked)
        #expect(AppLockModel(defaults: store) { true }.locked, "the setting persists and a cold launch is covered")
    }
}
