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

private final class RecordingPairing: DevicePairingService, Sendable {
    let uris = Mutex<[String]>([])

    func pairDevice(uri: String) async throws(PairingFailure) -> PairedHost {
        uris.withLock { $0.append(uri) }
        return studio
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

    /// UXQ-3: a pasted link with surrounding whitespace reaches the parser trimmed, without the camera.
    @Test func aPastedLinkIsTrimmedAndPairsWithoutTheCamera() async {
        let service = RecordingPairing()
        let model = DevicePairingModel(service: service, camera: FakeCamera(.denied))
        await model.scanTapped()
        #expect(model.phase == .cameraDenied)
        await model.scanned("  tether://pair?v=1&otp=x\n")
        #expect(model.phase == .paired(studio))
        #expect(service.uris.withLock { $0 } == ["tether://pair?v=1&otp=x"])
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
    /// What `RemoteHostConnector` does with a `Welcome.host_addrs` (through `PairedHostStore.refreshAddresses`).
    func readdress(_ hostID: String, to addresses: [String]) {
        stored.withLock { hosts in
            for index in hosts.indices where hosts[index].hostID == hostID { hosts[index].addresses = addresses }
        }
    }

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

        // `connectAll` dials hosts concurrently, so only the counts are fixed, not the order.
        #expect(await connector.dialled.sorted() == ["h1", "h2"])
        await model.connectAll()
        #expect(await connector.dialled.sorted() == ["h1", "h1", "h2"], "the revoked host is not retried")
        #expect(await connector.dialled.last == "h1")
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

/// Answers each dial from a script; the last outcome repeats. `gate` holds dial number `holdAt` until opened.
private actor ScriptedConnector: HostConnector {
    let script: [HostStatus]
    private(set) var dials = 0
    private(set) var disconnectedAll = 0
    private var held: CheckedContinuation<Void, Never>?
    let holdAt: Int?

    init(_ script: [HostStatus], holdAt: Int? = nil) {
        self.script = script
        self.holdAt = holdAt
    }

    func connect(_ host: PairedHost) async -> HostStatus {
        dials += 1
        let index = dials
        if index == holdAt { await withCheckedContinuation { held = $0 } }
        return script[min(index, script.count) - 1]
    }

    func release() {
        held?.resume()
        held = nil
    }

    func disconnect(_ hostID: String) async {}
    func disconnectAll() async { disconnectedAll += 1 }
}

/// First dial: the host's `Welcome` stores new addresses, then the link drops. Records what each dial used.
private actor ReaddressingConnector: HostConnector {
    let directory: FakeDirectory
    let fresh: [String]
    private(set) var dialled: [[String]] = []

    init(directory: FakeDirectory, fresh: [String]) {
        self.directory = directory
        self.fresh = fresh
    }

    func connect(_ host: PairedHost) async -> HostStatus {
        dialled.append(host.addresses)
        if dialled.count == 1 { directory.readdress(host.hostID, to: fresh) }
        return .offline
    }

    func disconnect(_ hostID: String) async {}
}

@MainActor func waitFor(_ what: String, _ condition: @MainActor () async -> Bool) async throws {
    for _ in 0..<200 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("timed out waiting for \(what)")
}

@MainActor @Suite struct ReconnectLoopTests {
    let backoff = ReconnectBackoff(initial: .milliseconds(5), cap: .milliseconds(20), random: { 0.5 })

    @Test func theBackoffStartsAt100msDoublesTo5sWithJitter() {
        let exact = ReconnectBackoff(random: { 0.5 })
        #expect(exact.delay(beforeAttempt: 0) == .zero, "the first attempt runs at once")
        #expect(exact.delay(beforeAttempt: 1) == .milliseconds(100))
        #expect(exact.delay(beforeAttempt: 2) == .milliseconds(200))
        #expect(exact.delay(beforeAttempt: 7) == .seconds(5), "capped at 5 s")
        #expect(exact.delay(beforeAttempt: 30) == .seconds(5))
        #expect(ReconnectBackoff(random: { 0 }).delay(beforeAttempt: 1) == .milliseconds(80), "-20 %")
        #expect(ReconnectBackoff(random: { 1 }).delay(beforeAttempt: 7) == .seconds(6), "+20 %")
    }

    @Test func theForegroundDialsUntilTheHostAnswersAndShowsItOfflineMeanwhile() async throws {
        let connector = ScriptedConnector([.offline, .offline, .connected(sessions: 1)], holdAt: 3)
        let model = PairedHostsModel(directory: FakeDirectory([studio]), connector: connector, backoff: backoff)
        model.enterForeground()
        try await waitFor("the third dial") { await connector.dials == 3 }
        #expect(model.rows.first?.status == .offline, "two failed attempts: asleep or offline")
        #expect(model.link("h1")?.isUnreachable == true)
        await connector.release()
        try await waitFor("connected") { model.rows.first?.status == .connected(sessions: 1) }
    }

    @Test func theBackgroundStopsEveryAttemptAndClosesTheLinks() async throws {
        let connector = ScriptedConnector([.offline])
        let model = PairedHostsModel(directory: FakeDirectory([studio]), connector: connector, backoff: backoff)
        model.enterForeground()
        try await waitFor("a few dials") { await connector.dials >= 3 }
        await model.enterBackground()
        let dials = await connector.dials
        try await Task.sleep(for: .milliseconds(150))
        #expect(await connector.dials == dials, "no attempt and no timer in the background (AD-5)")
        #expect(await connector.disconnectedAll == 1)
        #expect(!model.isForeground)
    }

    /// The addresses a `Welcome` stored are the ones the next dial uses, without a trip to the background.
    @Test func eachDialUsesTheAddressesStoredSinceTheLastOne() async throws {
        let directory = FakeDirectory([studio])
        let fresh = ["2001:db8::a", "100.64.0.9"]
        let connector = ReaddressingConnector(directory: directory, fresh: fresh)
        let model = PairedHostsModel(directory: directory, connector: connector, backoff: backoff)
        model.enterForeground()
        try await waitFor("a second dial") { await connector.dialled.count >= 2 }
        await model.enterBackground()
        #expect(await connector.dialled[0] == studio.addresses)
        #expect(await connector.dialled[1] == fresh)
    }

    @Test func aNetworkChangeOrRetryDialsAtOnce() async throws {
        let connector = ScriptedConnector([.offline, .offline, .connected(sessions: 0)])
        let slow = ReconnectBackoff(initial: .seconds(30), cap: .seconds(30), random: { 0.5 })
        let model = PairedHostsModel(directory: FakeDirectory([studio]), connector: connector, backoff: slow)
        model.enterForeground()
        try await waitFor("the first dial") { await connector.dials == 1 }
        model.networkChanged()
        try await waitFor("an immediate dial on the path change") { await connector.dials == 2 }
        model.retry("h1")
        try await waitFor("connected through Retry") { model.rows.first?.status == .connected(sessions: 0) }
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
