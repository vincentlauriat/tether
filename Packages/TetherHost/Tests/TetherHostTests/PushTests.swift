#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(OSLog)
import OSLog
#endif
import Synchronization
import Testing
import TetherCore
import TetherTransport
@testable import TetherHost

// MARK: - Support

/// A fake APNs: records every request and answers with `responder`. Never touches the network.
final class FakeAPNs: APNsHTTPClient {
    private let state = Mutex<(requests: [URLRequest], resets: Int)>(([], 0))
    private let responder: Mutex<@Sendable (URLRequest) -> (Int, String)>

    init(_ responder: @escaping @Sendable (URLRequest) -> (Int, String) = { _ in (200, "") }) {
        self.responder = Mutex(responder)
    }

    func answer(_ responder: @escaping @Sendable (URLRequest) -> (Int, String)) {
        self.responder.withLock { $0 = responder }
    }

    func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        state.withLock { $0.requests.append(request) }
        let (status, body) = responder.withLock { $0 }(request)
        return (status, Data(body.utf8))
    }

    func reset() {
        state.withLock { $0.resets += 1 }
    }

    var requests: [URLRequest] { state.withLock { $0.requests } }
    var resets: Int { state.withLock { $0.resets } }
}

enum PushFixtures {
    static let teamID = "TEAM123456"
    static let keyID = "KEY1234567"
    static let hostID = "hostidhostidhostidhostid22"
    static let sessionID = WireID(string: "0190f3a2-7c4e-7000-8000-00000000c0de")!
    static let token = String(repeating: "ab", count: 32)
    static let bundleID = "fr.lauriat.tether.ios"

    static func key() -> P256.Signing.PrivateKey { P256.Signing.PrivateKey() }

    static func credentials(_ key: P256.Signing.PrivateKey = key()) throws -> APNsCredentials {
        try APNsCredentials(teamID: teamID, keyID: keyID, privateKey: key)
    }

    static func registration(_ token: String = token, environment: PushEnvironment = .sandbox) -> PushRegistration {
        PushRegistration(token: token, environment: environment, bundleID: bundleID,
                         registeredAt: Date(timeIntervalSince1970: 1_764_547_200))
    }

    /// Writes `devices.json` with `devices` and loads it into a fresh store.
    static func pairingStore(_ storage: HostStorage, devices: [PairedDevice], clock: TestClock) async throws
        -> PairingStore {
        try storage.prepare()
        let data = try HostJSON.encoder().encode(DevicesFile(devices: devices))
        try HostStorage.writeAtomically(data, to: storage.devicesURL)
        let store = PairingStore(storage: storage, hostID: hostID, hostSPKI: Data(repeating: 7, count: 32),
                                 now: { clock.now })
        try await store.load()
        return store
    }

    static func device(_ id: String, push: PushRegistration? = registration()) -> PairedDevice {
        PairedDevice(deviceID: id, spki: Data(SHA256.hash(data: Data(id.utf8))), name: id,
                     pairedAt: Date(timeIntervalSince1970: 1_764_547_200), push: push)
    }
}

/// A `PushService` on a temporary root, with `devices` paired, an imported key and a fake APNs.
struct PushRig {
    let service: PushService
    let transport: DirectAPNsTransport
    let apns: FakeAPNs
    let pairing: PairingStore
    let storage: HostStorage
    let keys: InMemoryKeyStore
    let clock: TestClock
    let credentials: APNsCredentials?
}

func withPushRig<T>(devices: [PairedDevice] = [PushFixtures.device("iphone")], imported: Bool = true,
                    policy: PushService.Policy = PushService.Policy(),
                    _ body: (PushRig) async throws -> T) async throws -> T {
    try await withTempRoot { root in
        let clock = TestClock()
        let storage = HostStorage(root: root)
        let pairing = try await PushFixtures.pairingStore(storage, devices: devices, clock: clock)
        let keys = InMemoryKeyStore()
        let store = APNsCredentialStore(store: keys)
        var credentials: APNsCredentials?
        if imported {
            let made = try PushFixtures.credentials()
            try store.save(made)
            credentials = made
        }
        let apns = FakeAPNs()
        let transport = DirectAPNsTransport(client: apns, credentials: nil, clock: { clock.now })
        let service = PushService(hostID: PushFixtures.hostID, devices: pairing, credentials: store,
                                  transport: transport, policy: policy, clock: { clock.now })
        await service.start()
        return try await body(PushRig(service: service, transport: transport, apns: apns, pairing: pairing,
                                      storage: storage, keys: keys, clock: clock, credentials: credentials))
    }
}

extension PushRig {
    func update(_ update: SessionUpdate, connected: Set<String> = []) async {
        await service.sessionUpdated(update, connectedDevices: connected)
        await service.drain()
    }

    func approval(_ session: WireID = PushFixtures.sessionID, connected: Set<String> = []) async {
        await update(SessionUpdate(sessionID: session, agentState: .waitingForApproval), connected: connected)
    }

    func devicesFile() throws -> [String: Any] {
        try readJSONObject(storage.devicesURL)
    }
}

/// The parts of a JWT, decoded.
func jwtParts(_ token: String) throws -> (header: [String: Any], claims: [String: Any], input: String, signature: Data) {
    let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    try #require(parts.count == 3)
    let headerData = try #require(Base64URL.decode(parts[0]))
    let claimsData = try #require(Base64URL.decode(parts[1]))
    let signature = try #require(Base64URL.decode(parts[2]))
    let header = try #require(try JSONSerialization.jsonObject(with: headerData) as? [String: Any])
    let claims = try #require(try JSONSerialization.jsonObject(with: claimsData) as? [String: Any])
    return (header, claims, parts[0] + "." + parts[1], signature)
}

func bearer(_ request: URLRequest) -> String? {
    request.value(forHTTPHeaderField: "authorization").map { String($0.dropFirst("bearer ".count)) }
}

// MARK: - Credentials and JWT

@Suite struct APNsCredentialTests {
    @Test func aP8IsValidatedAndStoredOnlyInTheKeyStore() throws {
        let key = PushFixtures.key()
        let keys = InMemoryKeyStore()
        let store = APNsCredentialStore(store: keys)
        let imported = try store.importKey(teamID: " TEAM123456\n", keyID: "KEY1234567", p8: key.pemRepresentation)
        #expect(imported.teamID == "TEAM123456" && imported.keyID == "KEY1234567")
        #expect(keys.accounts == [APNsCredentialStore.account])
        let loaded = try #require(try store.load())
        #expect(loaded.publicKey.rawRepresentation == key.publicKey.rawRepresentation)
        #expect(APNsCredentialStore.keychainService == "fr.lauriat.tether.apns")
        // Redacted descriptions: neither the PEM nor the raw scalar leaks through interpolation.
        let pemBody = key.pemRepresentation.split(separator: "\n")[1]
        for text in ["\(loaded)", String(reflecting: loaded),
                     "\(HostKeyImport(requestID: WireID.makeV7(), keyID: "K", teamID: "T", privateKeyPEM: key.pemRepresentation))"] {
            #expect(text.contains("redacted") && !text.contains(pemBody))
        }
    }

    @Test func badIdsOrKeysAreRefusedAndNothingIsStored() throws {
        let keys = InMemoryKeyStore()
        let store = APNsCredentialStore(store: keys)
        let pem = PushFixtures.key().pemRepresentation
        #expect(throws: APNsCredentialError.invalidTeamID) { try store.importKey(teamID: "team123456", keyID: "KEY1234567", p8: pem) }
        #expect(throws: APNsCredentialError.invalidKeyID) { try store.importKey(teamID: "TEAM123456", keyID: "KEY12", p8: pem) }
        #expect(throws: APNsCredentialError.invalidKey) { try store.importKey(teamID: "TEAM123456", keyID: "KEY1234567", p8: "not a key") }
        // A P-384 key is a valid PKCS#8 PEM, but not an APNs key.
        #expect(throws: APNsCredentialError.invalidKey) {
            try store.importKey(teamID: "TEAM123456", keyID: "KEY1234567", p8: P384.Signing.PrivateKey().pemRepresentation)
        }
        #expect(keys.accounts.isEmpty)
        #expect(try store.load() == nil)
        keys.saveKey(Data("garbage".utf8), account: APNsCredentialStore.account)
        #expect(throws: APNsCredentialError.corruptStore) { try store.load() }
    }

    @Test func theJWTHasAppleShapeAndVerifiesWithThePublicKey() throws {
        let credentials = try PushFixtures.credentials()
        let issued = Date(timeIntervalSince1970: 1_764_547_200.9)
        let token = try APNsJWT.make(credentials, issuedAt: issued)
        let parts = try jwtParts(token)
        #expect(parts.header.count == 2 && parts.header["alg"] as? String == "ES256"
            && parts.header["kid"] as? String == PushFixtures.keyID)
        #expect(parts.claims.count == 2 && parts.claims["iss"] as? String == PushFixtures.teamID
            && parts.claims["iat"] as? Int == 1_764_547_200)
        #expect(parts.signature.count == 64, "raw r||s, not DER")
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: parts.signature)
        #expect(credentials.publicKey.isValidSignature(signature, for: Data(parts.input.utf8)))
        let other = try PushFixtures.credentials()
        #expect(!other.publicKey.isValidSignature(signature, for: Data(parts.input.utf8)))
    }

    @Test func theTokenIsReusedFor40MinutesAndNeverReMintedWithin20() throws {
        let credentials = try PushFixtures.credentials()
        let t0 = Date(timeIntervalSince1970: 1_764_547_200)
        var cache = APNsTokenCache()
        let first = try cache.token(for: credentials, now: t0)
        #expect(try cache.token(for: credentials, now: t0.addingTimeInterval(39 * 60)) == first)
        let refreshedYoung = cache.expire(now: t0.addingTimeInterval(10 * 60))
        #expect(!refreshedYoung, "a forced refresh before 20 min is refused")
        #expect(try cache.token(for: credentials, now: t0.addingTimeInterval(10 * 60)) == first)
        let second = try cache.token(for: credentials, now: t0.addingTimeInterval(41 * 60))
        #expect(second != first && cache.issuedAt == t0.addingTimeInterval(41 * 60))
        let refreshedOld = cache.expire(now: t0.addingTimeInterval(41 * 60 + 20 * 60))
        #expect(refreshedOld)
        let third = try cache.token(for: credentials, now: t0.addingTimeInterval(61 * 60 + 1))
        #expect(third != second)
        // A new key id never reuses the old token.
        let rotated = try APNsCredentials(teamID: PushFixtures.teamID, keyID: "NEWKEY0001", privateKey: PushFixtures.key())
        let fourth = try cache.token(for: rotated, now: t0.addingTimeInterval(62 * 60))
        #expect(try jwtParts(fourth).header["kid"] as? String == "NEWKEY0001")
    }
}

// MARK: - Requests

@Suite struct APNsRequestTests {
    let expiration = Date(timeIntervalSince1970: 1_764_547_800)

    func request(_ kind: PushAlertKind, environment: PushEnvironment = .production, requestID: WireID? = nil)
        throws -> URLRequest {
        let notification = APNsNotification(kind: kind, hostID: PushFixtures.hostID, sessionID: PushFixtures.sessionID,
                                            requestID: requestID, expiration: expiration)
        let target = PushTarget(deviceID: "iphone", token: PushFixtures.token, environment: environment,
                                bundleID: PushFixtures.bundleID)
        return try #require(APNsEndpoint.request(for: notification, to: target, providerToken: "JWT"))
    }

    @Test func approvalRequestMatchesTheGolden() throws {
        let request = try request(.approval)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.push.apple.com/3/device/\(PushFixtures.token)")
        // Header names are case-insensitive in HTTP/2 (sent lowercase); compare them lowercased.
        let headers = Dictionary(uniqueKeysWithValues: (request.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) })
        #expect(headers == [
            "authorization": "bearer JWT",
            "apns-push-type": "alert",
            "apns-topic": "fr.lauriat.tether.ios",
            "apns-priority": "10",
            "apns-expiration": "1764547800",
            "apns-collapse-id": "approval.0190f3a2-7c4e-7000-8000-00000000c0de",
            "content-type": "application/json",
        ])
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body == #"{"aps":{"alert":{"body":"A session needs your approval"},"interruption-level":"time-sensitive","sound":"default","thread-id":"hostidhostidhostidhostid22"},"tether":{"kind":"approval","session_id":"0190f3a2-7c4e-7000-8000-00000000c0de"}}"#)
    }

    @Test func inputAndErrorRequestsMatchTheGoldens() throws {
        let input = try request(.waitingForInput, environment: .sandbox)
        #expect(input.url?.host() == "api.sandbox.push.apple.com")
        #expect(input.value(forHTTPHeaderField: "apns-priority") == "10")
        #expect(input.value(forHTTPHeaderField: "apns-collapse-id") == "waiting_for_input.0190f3a2-7c4e-7000-8000-00000000c0de")
        #expect(String(decoding: try #require(input.httpBody), as: UTF8.self) == #"{"aps":{"alert":{"body":"A session is waiting for your input"},"interruption-level":"active","sound":"default","thread-id":"hostidhostidhostidhostid22"},"tether":{"kind":"waiting_for_input","session_id":"0190f3a2-7c4e-7000-8000-00000000c0de"}}"#)
        let requestID = WireID(string: "0190f3a2-7c4e-7000-8000-0000000000aa")!
        let error = try request(.error, requestID: requestID)
        #expect(error.value(forHTTPHeaderField: "apns-priority") == "5")
        #expect(String(decoding: try #require(error.httpBody), as: UTF8.self) == #"{"aps":{"alert":{"body":"A session stopped with an error"},"interruption-level":"active","sound":"default","thread-id":"hostidhostidhostidhostid22"},"tether":{"kind":"error","request_id":"0190f3a2-7c4e-7000-8000-0000000000aa","session_id":"0190f3a2-7c4e-7000-8000-00000000c0de"}}"#)
        for kind in PushAlertKind.allCases {
            #expect(try request(kind).value(forHTTPHeaderField: "apns-collapse-id")!.utf8.count <= 64)
            #expect(try request(kind).httpBody!.count < 4096)
        }
    }

    @Test func onlyTheTwoAPNsHostsAreReachable() async throws {
        #expect(APNsEndpoint.allowedHosts == ["api.push.apple.com", "api.sandbox.push.apple.com"])
        #expect(APNsEndpoint.base(for: PushEnvironment(rawValue: "staging")) == nil)
        let client = URLSessionAPNsClient()
        await #expect(throws: APNsDestinationRefused(host: "example.com")) {
            _ = try await client.send(URLRequest(url: URL(string: "https://example.com/3/device/ab")!))
        }
        await #expect(throws: APNsDestinationRefused(host: "api.push.apple.com")) {
            _ = try await client.send(URLRequest(url: URL(string: "http://api.push.apple.com/3/device/ab")!))
        }
    }

    @Test func responseReasonsAreClassified() {
        func outcome(_ status: Int, _ reason: String?) -> APNsOutcome {
            APNsOutcome.classify(status: status, body: Data((reason.map { #"{"reason":"\#($0)"}"# } ?? "").utf8))
        }
        #expect(outcome(200, nil) == .delivered)
        #expect(outcome(400, "BadDeviceToken") == .deadToken("BadDeviceToken"))
        #expect(outcome(400, "DeviceTokenNotForTopic") == .deadToken("DeviceTokenNotForTopic"))
        #expect(outcome(410, "Unregistered") == .deadToken("Unregistered"))
        #expect(outcome(410, "ExpiredToken") == .deadToken("ExpiredToken"))
        #expect(outcome(410, nil) == .deadToken("Unregistered"))
        #expect(outcome(403, "ExpiredProviderToken") == .expiredProviderToken)
        #expect(outcome(403, "InvalidProviderToken") == .providerKeyRejected("InvalidProviderToken"))
        #expect(outcome(403, "BadEnvironmentKeyIdInToken") == .providerKeyRejected("BadEnvironmentKeyIdInToken"))
        #expect(outcome(403, "UnrelatedKeyIdInToken") == .providerKeyRejected("UnrelatedKeyIdInToken"))
        #expect(outcome(429, "TooManyProviderTokenUpdates") == .tooManyProviderTokenUpdates)
        #expect(outcome(429, "TooManyRequests") == .throttled)
        #expect(outcome(503, "ServiceUnavailable") == .failed(status: 503, reason: "ServiceUnavailable"))
    }
}

// MARK: - Dispatcher

@Suite(.serialized) struct PushServiceTests {
    @Test func agentStateChangesPickTheAlert() {
        let id = PushFixtures.sessionID
        #expect(PushService.alertKind(for: SessionUpdate(sessionID: id, agentState: .waitingForApproval)) == .approval)
        #expect(PushService.alertKind(for: SessionUpdate(sessionID: id, agentState: .waitingForInput)) == .waitingForInput)
        #expect(PushService.alertKind(for: SessionUpdate(sessionID: id, hookSilent: true)) == .error)
        #expect(PushService.alertKind(for: SessionUpdate(sessionID: id, state: .exited, exitReason: .processExited,
                                                         exitCode: 1)) == .error)
        for quiet in [SessionUpdate(sessionID: id, agentState: .working), SessionUpdate(sessionID: id, agentState: .idle),
                      SessionUpdate(sessionID: id, agentState: .done), SessionUpdate(sessionID: id, hookSilent: false),
                      SessionUpdate(sessionID: id, state: .exited, exitReason: .processExited, exitCode: 0),
                      SessionUpdate(sessionID: id, state: .exited, exitReason: .killed, exitCode: 137),
                      SessionUpdate(sessionID: id, state: .exited, exitReason: .hostRestarted)] {
            #expect(PushService.alertKind(for: quiet) == nil, "\(quiet)")
        }
    }

    @Test func anApprovalGoesToEveryUnconnectedDeviceWithAValidToken() async throws {
        let devices = [PushFixtures.device("iphone"),
                       PushFixtures.device("ipad", push: PushFixtures.registration(String(repeating: "cd", count: 32),
                                                                                   environment: .production)),
                       PushFixtures.device("mac", push: nil)]
        try await withPushRig(devices: devices) { rig in
            #expect(await rig.service.isReady)
            await rig.approval(connected: ["ipad"])
            let sent = rig.apns.requests
            #expect(sent.map { $0.url?.absoluteString } == ["https://api.sandbox.push.apple.com/3/device/\(PushFixtures.token)"])
            let token = try #require(bearer(sent[0]))
            let parts = try jwtParts(token)
            let signature = try P256.Signing.ECDSASignature(rawRepresentation: parts.signature)
            #expect(try #require(rig.credentials).publicKey.isValidSignature(signature, for: Data(parts.input.utf8)))
            #expect(await rig.service.isReachable(deviceID: "iphone"))
            #expect(await !rig.service.isReachable(deviceID: "mac"))
        }
    }

    @Test func withNoKeyNothingIsSent() async throws {
        try await withPushRig(imported: false) { rig in
            #expect(await !rig.service.isReady)
            await rig.approval()
            #expect(rig.apns.requests.isEmpty)
            #expect(await !rig.service.isReachable(deviceID: "iphone"))
        }
    }

    @Test func duplicatesWithin30SecondsAreNotResent() async throws {
        try await withPushRig { rig in
            await rig.approval()
            rig.clock.advance(10)
            await rig.approval()
            #expect(rig.apns.requests.count == 1)
            await rig.update(SessionUpdate(sessionID: PushFixtures.sessionID, agentState: .waitingForInput))
            #expect(rig.apns.requests.count == 2, "another kind is another alert")
            rig.clock.advance(31)
            await rig.approval()
            #expect(rig.apns.requests.count == 3)
        }
    }

    @Test func aDeviceGetsAtMostSixPushesAMinute() async throws {
        try await withPushRig { rig in
            for _ in 0..<8 {
                await rig.approval(WireID.makeV7())
            }
            #expect(rig.apns.requests.count == 6)
            rig.clock.advance(61)
            await rig.approval(WireID.makeV7())
            #expect(rig.apns.requests.count == 7)
        }
    }

    @Test func deadTokensAreMarkedInvalidAndNoLongerUsed() async throws {
        for (status, reason) in [(400, "BadDeviceToken"), (410, "Unregistered"), (410, "ExpiredToken"),
                                 (400, "DeviceTokenNotForTopic")] {
            try await withPushRig { rig in
                rig.apns.answer { _ in (status, #"{"reason":"\#(reason)"}"#) }
                await rig.approval()
                let device = try #require((try rig.devicesFile()["devices"] as? [[String: Any]])?.first)
                let push = try #require(device["push"] as? [String: Any])
                #expect(push["token"] as? String == PushFixtures.token && push["invalid_at"] is String, "\(reason)")
                #expect(await rig.pairing.pushTargets().isEmpty)
                #expect(await !rig.service.isReachable(deviceID: "iphone"))
                rig.clock.advance(60)
                await rig.approval(WireID.makeV7())
                #expect(rig.apns.requests.count == 1, "\(reason): no second send to a dead token")
                // Registering again revives the device.
                #expect(await rig.service.register(deviceID: "iphone", PushRegister(
                    token: String(repeating: "EF", count: 32), environment: .sandbox, bundleID: PushFixtures.bundleID)))
                #expect(await rig.pairing.pushTargets().map(\.token) == [String(repeating: "ef", count: 32)])
            }
        }
    }

    @Test func aRejectedProviderKeyStopsPushUntilAReImport() async throws {
        for reason in ["InvalidProviderToken", "BadEnvironmentKeyIdInToken"] {
            try await withPushRig { rig in
                rig.apns.answer { _ in (403, #"{"reason":"\#(reason)"}"#) }
                await rig.approval()
                #expect(await !rig.service.isReady)
                await rig.approval(WireID.makeV7())
                #expect(rig.apns.requests.count == 1)
                // Re-import: the JWT cache and the connections are dropped, push resumes with the new kid.
                rig.apns.answer { _ in (200, "") }
                let resetsBefore = rig.apns.resets
                try await rig.service.importKey(HostKeyImport(requestID: WireID.makeV7(), keyID: "NEWKEY0001",
                                                              teamID: PushFixtures.teamID,
                                                              privateKeyPEM: PushFixtures.key().pemRepresentation))
                #expect(await rig.service.isReady)
                #expect(rig.apns.resets == resetsBefore + 1)
                await rig.approval(WireID.makeV7())
                let last = try #require(rig.apns.requests.last)
                let token = try #require(bearer(last))
                #expect(try jwtParts(token).header["kid"] as? String == "NEWKEY0001")
            }
        }
    }

    @Test func anExpiredProviderTokenIsReMintedOnceWhenOldEnough() async throws {
        try await withPushRig { rig in
            await rig.approval(WireID.makeV7())
            let first = try #require(bearer(rig.apns.requests[0]))
            // Young token: APNs says expired, Tether does not re-mint (it would get TooManyProviderTokenUpdates).
            rig.clock.advance(5 * 60)
            rig.apns.answer { _ in (403, #"{"reason":"ExpiredProviderToken"}"#) }
            await rig.approval(WireID.makeV7())
            #expect(rig.apns.requests.count == 2 && bearer(rig.apns.requests[1]) == first)
            // Old enough: re-minted and retried once.
            rig.clock.advance(20 * 60)
            rig.apns.answer { request in bearer(request) == first ? (403, #"{"reason":"ExpiredProviderToken"}"#) : (200, "") }
            await rig.approval(WireID.makeV7())
            let requests = rig.apns.requests
            #expect(requests.count == 4)
            #expect(bearer(requests[2]) == first && bearer(requests[3]) != first)
            #expect(await rig.service.isReady)
        }
    }

    @Test func throttlingBacksTheDeviceOffAndTokenUpdateErrorsAreNotRetried() async throws {
        try await withPushRig { rig in
            rig.apns.answer { _ in (429, #"{"reason":"TooManyRequests"}"#) }
            await rig.approval(WireID.makeV7())
            rig.apns.answer { _ in (200, "") }
            rig.clock.advance(30)
            await rig.approval(WireID.makeV7())
            #expect(rig.apns.requests.count == 1, "backed off for 60 s")
            rig.clock.advance(31)
            await rig.approval(WireID.makeV7())
            #expect(rig.apns.requests.count == 2)
            rig.apns.answer { _ in (429, #"{"reason":"TooManyProviderTokenUpdates"}"#) }
            rig.clock.advance(1)
            await rig.approval(WireID.makeV7())
            #expect(rig.apns.requests.count == 3, "no retry")
            #expect(await rig.service.isReady)
        }
    }

    @Test func invalidPushRegistersAreRefused() async throws {
        try await withPushRig(devices: [PushFixtures.device("iphone", push: nil)]) { rig in
            let good = PushRegister(token: PushFixtures.token, environment: .production, bundleID: PushFixtures.bundleID)
            let bad = [
                PushRegister(token: "abc", environment: .production, bundleID: PushFixtures.bundleID),
                PushRegister(token: "zz" + String(PushFixtures.token.dropFirst(2)), environment: .production,
                             bundleID: PushFixtures.bundleID),
                PushRegister(token: "../" + PushFixtures.token, environment: .production, bundleID: PushFixtures.bundleID),
                PushRegister(token: String(repeating: "ab", count: 201), environment: .production, bundleID: PushFixtures.bundleID),
                PushRegister(token: PushFixtures.token, environment: PushEnvironment(rawValue: "staging"),
                             bundleID: PushFixtures.bundleID),
                PushRegister(token: PushFixtures.token, environment: .production, bundleID: "com.example.app"),
                PushRegister(token: PushFixtures.token, environment: .production, bundleID: "fr.lauriat.tether.ios\r\nx: y"),
            ]
            for message in bad {
                #expect(await !rig.service.register(deviceID: "iphone", message), "\(message)")
            }
            #expect(await !rig.service.register(deviceID: "unknown", good))
            #expect(await rig.pairing.pushTargets().isEmpty)
            #expect(await rig.service.register(deviceID: "iphone", good))
            #expect(await rig.pairing.pushTargets().count == 1)
        }
    }
}

// MARK: - Wiring through the server

@Suite(.serialized) struct PushWiringTests {
    let host: TLSIdentity
    let device: TLSIdentity
    let other: TLSIdentity

    init() throws {
        host = try TLSIdentity.loadOrCreate(store: InMemoryKeyStore(), account: "host", commonName: "tether-host")
        device = try TLSIdentity.generate(commonName: "tether-phone")
        other = try TLSIdentity.generate(commonName: "tether-pad")
    }

    // Through the pairing server and a TLS client: Apple platforms only (the client is Network.framework).
    #if canImport(Network)
    @Test func aPairedDeviceRegistersItsTokenOverTLSAndItSurvivesRewrites() async throws {
        let clock = TestClock()
        try await withPairingServer(host: host, clock: clock) { server, pairing, storage, port, local in
            let devices = [PairedDevice(deviceID: device.id, spki: device.spkiHash, name: "Phone", pairedAt: clock.now),
                           PairedDevice(deviceID: other.id, spki: other.spkiHash, name: "Pad", pairedAt: clock.now)]
            try HostStorage.writeAtomically(try HostJSON.encoder().encode(DevicesFile(devices: devices)),
                                            to: storage.devicesURL)
            try await pairing.load()
            let apns = FakeAPNs()
            let service = PushService(hostID: host.id, devices: pairing,
                                      credentials: APNsCredentialStore(store: InMemoryKeyStore()),
                                      transport: DirectAPNsTransport(client: apns, credentials: nil), clock: { clock.now })
            await service.start()
            await server.servePush(service)

            // The Mac's own socket has no token worth keeping: ignored.
            local.send(.pushRegister(PushRegister(token: PushFixtures.token, environment: .sandbox,
                                                  bundleID: PushFixtures.bundleID)))
            let client = try await TLSRawClient(port: port, identity: device, hostPin: host.spkiHash)
            defer { client.close() }
            try await client.hello()
            _ = try await client.receive { if case .welcome = $0 { true } else { false } }
            try await client.send(.pushRegister(PushRegister(token: PushFixtures.token.uppercased(), environment: .sandbox,
                                                             bundleID: PushFixtures.bundleID)))
            try await waitUntil("the token is stored") { await !pairing.pushTargets().isEmpty }
            #expect(await pairing.pushTargets() == [PushTarget(deviceID: device.id, token: PushFixtures.token,
                                                               environment: .sandbox, bundleID: PushFixtures.bundleID)])
            #expect(await server.connectedDeviceIDs() == [device.id])
            let stored = try #require((try readJSONObject(storage.devicesURL)["devices"] as? [[String: Any]])?
                .first { $0["device_id"] as? String == device.id }?["push"] as? [String: Any])
            #expect(stored["token"] as? String == PushFixtures.token && stored["environment"] as? String == "sandbox"
                && stored["bundle_id"] as? String == PushFixtures.bundleID && stored["registered_at"] is String)
            // Revoking another device rewrites devices.json and keeps this registration.
            #expect(try await server.revokeDevice(other.id))
            #expect(await pairing.pushTargets().count == 1)
            let reloaded = PairingStore(storage: storage, hostID: host.id, hostSPKI: host.spkiHash)
            try await reloaded.load()
            #expect(await reloaded.pushTargets().count == 1)
        }
    }

    @Test func hostKeyImportOnTheLocalSocketStoresTheKeyOrAnswersANonFatalError() async throws {
        try await withPairingServer(host: host) { server, pairing, _, _, local in
            let keys = InMemoryKeyStore()
            let service = PushService(hostID: host.id, devices: pairing, credentials: APNsCredentialStore(store: keys),
                                      transport: DirectAPNsTransport(client: FakeAPNs(), credentials: nil))
            await service.start()
            await server.servePush(service)
            let bad = WireID.makeV7()
            local.send(.hostKeyImport(HostKeyImport(requestID: bad, keyID: PushFixtures.keyID, teamID: PushFixtures.teamID,
                                                    privateKeyPEM: "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----")))
            let refused = try await local.receive(until: { if case .error = $0 { true } else { false } })
            guard case .error(let error) = refused.last else {
                Issue.record("no Error")
                return
            }
            #expect(error.code == "push.key_invalid" && !error.fatal && error.ref == bad.string)
            #expect(!error.message.contains("AAAA"))
            let readyAfterRefusal = await service.isReady
            #expect(keys.accounts.isEmpty && !readyAfterRefusal)
            // The socket stays open: the next import succeeds on it.
            let good = WireID.makeV7()
            local.send(.hostKeyImport(HostKeyImport(requestID: good, keyID: PushFixtures.keyID, teamID: PushFixtures.teamID,
                                                    privateKeyPEM: PushFixtures.key().pemRepresentation)))
            let answers = try await local.receive(until: { if case .hostOK = $0 { true } else { false } })
            guard case .hostOK(let ok) = answers.last else {
                Issue.record("no host.ok")
                return
            }
            #expect(ok.requestID == good)
            let readyAfterImport = await service.isReady
            #expect(keys.accounts == [APNsCredentialStore.account] && readyAfterImport)
        }
    }

    /// `host.push_status_get` (second pass): the Mac reads "Push ready" back after a relaunch, and never a secret.
    @Test func hostPushStatusAnswersTheStateWithNonSecretIds() async throws {
        try await withPairingServer(host: host) { server, pairing, _, _, local in
            func status() async throws -> HostPushStatus {
                let id = WireID.makeV7()
                local.send(.hostPushStatusGet(HostRequest(requestID: id)))
                let answers = try await local.receive(until: { if case .hostPushStatus = $0 { true } else { false } })
                guard case .hostPushStatus(let status) = answers.last else { throw CancellationError() }
                #expect(status.requestID == id)
                return status
            }
            // No PushService yet (tetherd boots one; a bare server answers "not configured").
            #expect(try await status().state == .notConfigured)
            let keys = InMemoryKeyStore()
            let apns = FakeAPNs()
            let service = PushService(hostID: host.id, devices: pairing, credentials: APNsCredentialStore(store: keys),
                                      transport: DirectAPNsTransport(client: apns, credentials: nil))
            await service.start()
            await server.servePush(service)
            let unset = try await status()
            #expect(unset.state == .notConfigured && unset.keyID == nil && unset.teamID == nil)
            let pem = PushFixtures.key().pemRepresentation
            try await service.importKey(HostKeyImport(requestID: WireID.makeV7(), keyID: PushFixtures.keyID,
                                                      teamID: PushFixtures.teamID, privateKeyPEM: pem))
            let ready = try await status()
            #expect(ready.state == .ready && ready.keyID == PushFixtures.keyID && ready.teamID == PushFixtures.teamID)
            let encoded = try TSPMessage.hostPushStatus(ready).encodedFrame()
            #expect(!String(decoding: encoded, as: UTF8.self).contains("PRIVATE KEY"))
        }
    }

    #endif

    @Test func aRejectedKeyReadsRejected() async throws {
        try await withPushRig { rig in
            #expect(await rig.service.status().state == .ready)
            rig.apns.answer { _ in (403, #"{"reason":"InvalidProviderToken"}"#) }
            await rig.approval()
            let status = await rig.service.status()
            #expect(status.state == .rejected && status.keyID == PushFixtures.keyID)
        }
        try await withPushRig(imported: false) { rig in
            #expect(await rig.service.status().state == .notConfigured)
        }
    }

    /// `tetherd --push-record FILE`: the smoke host's alerts go to a file, never to the network.
    @Test func theRecordingTransportWritesEachAlertAndSendsNothing() async throws {
        try await withTempRoot { root in
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let file = root.appending(path: "pushes.jsonl")
            let transport = RecordingPushTransport(file: file)
            let note = APNsNotification(kind: .approval, hostID: PushFixtures.hostID, sessionID: PushFixtures.sessionID,
                                        requestID: WireID.makeV7(), expiration: Date())
            let target = PushTarget(deviceID: "iphone", token: PushFixtures.token, environment: .sandbox,
                                    bundleID: PushFixtures.bundleID)
            #expect(await transport.deliver(note, to: target) == .notConfigured)
            await transport.credentialsChanged(try PushFixtures.credentials())
            #expect(await transport.deliver(note, to: target) == .answered(.delivered))
            #expect(await transport.deliver(note, to: target) == .answered(.delivered))
            let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            #expect(lines.count == 2)
            let first = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
            #expect(first["device_id"] as? String == "iphone")
            #expect(first["environment"] as? String == "sandbox")
            let payload = try #require(first["payload"] as? [String: Any])
            let tether = try #require(payload["tether"] as? [String: Any])
            #expect(tether["kind"] as? String == "approval")
            #expect(tether["request_id"] as? String == note.requestID?.string)
        }
    }

    /// The story's path end to end: a Claude Code PermissionRequest hook for a hosted session raises an Approval
    /// (the device is reachable by push), and the broker sends a content-free alert with the real `request_id`
    /// (E03 story 3). The hook stays parked; the test drops it.
    @Test func aPermissionRequestHookSendsAContentFreeAlert() async throws {
        try await withAgentHost { host in
            let clock = TestClock()
            let pairing = try await PushFixtures.pairingStore(host.storage, devices: [PushFixtures.device("iphone")],
                                                              clock: clock)
            let keys = InMemoryKeyStore()
            let store = APNsCredentialStore(store: keys)
            try store.save(try PushFixtures.credentials())
            let apns = FakeAPNs()
            let service = PushService(hostID: "testhost", devices: pairing, credentials: store,
                                      transport: DirectAPNsTransport(client: apns, credentials: nil))
            await service.start()
            await host.server.servePush(service)
            let session = try await host.registry.create(argv: ["/bin/cat"], cwd: host.storage.root.path(percentEncoded: false),
                                                         name: "secret-project-name")
            let post = Task {
                try await host.post(RecordedPayloads.permissionRequest, session: session.id,
                                    path: HookListener.permissionPath)
            }
            defer { post.cancel() }
            try await waitUntil("an alert is sent") { !apns.requests.isEmpty }
            await service.drain()
            let request = try #require(apns.requests.first)
            let requestID = try #require(await host.bridge.approvalBroker?.pendingIDs.first)
            #expect(String(decoding: try #require(request.httpBody), as: UTF8.self)
                .contains("\"request_id\":\"\(requestID.string)\""))
            #expect(request.value(forHTTPHeaderField: "apns-collapse-id") == "approval.\(session.id.string)")
            let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
            #expect(body.contains("A session needs your approval") && body.contains(session.id.string))
            for leak in ["secret-project-name", "/bin/cat", host.storage.root.path(percentEncoded: false), "Bash", "rm -rf",
                         toolInputSentinel, "/Users/owner", RecordedPayloads.claudeSessionID] {
                #expect(!body.contains(leak), "payload leaks \(leak)")
            }
        }
    }
}

// MARK: - Command line and logs

@Suite(.serialized) struct PushSecrecyTests {
    @Test func theImportCommandNeverEchoesTheKey() throws {
        let key = PushFixtures.key()
        let pemBody = String(key.pemRepresentation.split(separator: "\n")[1])
        let dir = FileManager.default.temporaryDirectory.appending(path: "tether-push-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p8 = dir.appending(path: "AuthKey_KEY1234567.p8")
        try Data(key.pemRepresentation.utf8).write(to: p8)
        let keys = InMemoryKeyStore()
        let store = APNsCredentialStore(store: keys)
        let output = Mutex("")
        let io = PushKeyCLI.IO(out: { line in output.withLock { $0 += line + "\n" } },
                               err: { line in output.withLock { $0 += line + "\n" } })
        #expect(PushKeyCLI.run(["status"], store: store, io: io) == PushKeyCLI.ExitCode.notConfigured.rawValue)
        #expect(PushKeyCLI.run(["import-key", "--team-id", PushFixtures.teamID, "--key-id", PushFixtures.keyID,
                                "--p8", p8.path(percentEncoded: false)], store: store, io: io) == 0)
        #expect(keys.accounts == [APNsCredentialStore.account])
        #expect(PushKeyCLI.run(["status"], store: store, io: io) == 0)
        #expect(PushKeyCLI.run(["import-key", "--team-id", "bad", "--key-id", PushFixtures.keyID,
                                "--p8", p8.path(percentEncoded: false)], store: store, io: io) == PushKeyCLI.ExitCode.refused.rawValue)
        #expect(PushKeyCLI.run(["import-key", "--team-id", PushFixtures.teamID, "--key-id", PushFixtures.keyID,
                                "--p8", dir.appending(path: "missing.p8").path(percentEncoded: false)], store: store,
                               io: io) == PushKeyCLI.ExitCode.ioError.rawValue)
        #expect(PushKeyCLI.run(["import-key", "--p8"], store: store, io: io) == PushKeyCLI.ExitCode.usage.rawValue)
        let text = output.withLock { $0 }
        #expect(text.contains("Push ready") && text.contains("Push not configured"))
        #expect(!text.contains(pemBody) && !text.contains("PRIVATE KEY"))
        // The file is left as the owner gave it.
        #expect(try String(contentsOf: p8, encoding: .utf8) == key.pemRepresentation)
    }

    /// Debug entries are not persisted, so the log scan below cannot see them: every value a push source file
    /// interpolates into a `logger` call, at any level, must be one of these non-secret expressions.
    @Test func pushLogLinesInterpolateOnlyNonSecretValues() throws {
        let allowed: Set<String> = [
            "deviceID", "target.deviceID", "reason", "reason ?? \"\"", "status", "error.message", "imported.keyID",
            "target.environment.rawValue",
        ]
        let push = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/TetherHost/Push")
        let files = try FileManager.default.contentsOfDirectory(at: push, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.count >= 5)
        let interpolation = /\\\((.+?)(?:, privacy: \.\w+)?\)/
        var seen = 0
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            for line in lines where line.contains("logger.") {
                for match in line.matches(of: interpolation) {
                    seen += 1
                    #expect(allowed.contains(String(match.1)), "\(file.lastPathComponent): \(line)")
                }
            }
        }
        #expect(seen > 5, "the scan found the logger lines")
    }

    // Reads the unified log: Apple platforms only.
    #if canImport(OSLog)
    @Test func neitherTheKeyNorAProviderTokenReachesTheLog() async throws {
        let since = Date().addingTimeInterval(-1)
        let sentinel = "push-log-probe-\(UUID().uuidString)"
        Logger(subsystem: TetherConstants.logSubsystem, category: "push-test").error("\(sentinel, privacy: .public)")
        let key = PushFixtures.key()
        let pemBody = String(key.pemRepresentation.split(separator: "\n")[1])
        var tokens: [String] = []
        try await withPushRig { rig in
            try await rig.service.importKey(HostKeyImport(requestID: WireID.makeV7(), keyID: PushFixtures.keyID,
                                                          teamID: PushFixtures.teamID, privateKeyPEM: key.pemRepresentation))
            await rig.approval()
            rig.apns.answer { _ in (410, #"{"reason":"Unregistered"}"#) }
            await rig.update(SessionUpdate(sessionID: PushFixtures.sessionID, agentState: .waitingForInput))
            _ = try? await rig.service.importKey(HostKeyImport(requestID: WireID.makeV7(), keyID: PushFixtures.keyID,
                                                               teamID: PushFixtures.teamID, privateKeyPEM: "x" + pemBody))
            tokens = rig.apns.requests.compactMap(bearer)
        }
        #expect(tokens.count == 2)
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        var sawSentinel = false
        var checked = 0
        for case let entry as OSLogEntryLog in try store.getEntries(at: store.position(date: since))
            where entry.subsystem == TetherConstants.logSubsystem {
            checked += 1
            let message = entry.composedMessage
            if message.contains(sentinel) { sawSentinel = true }
            #expect(!message.contains(pemBody), "\(message)")
            #expect(!message.contains(String(key.rawRepresentation.base64EncodedString().prefix(16))), "\(message)")
            for token in tokens {
                #expect(!message.contains(token) && !message.contains(token.split(separator: ".")[2]), "\(message)")
            }
        }
        #expect(sawSentinel, "the scan reads this process's log (positive control)")
        #expect(checked > 1)
    }
    #endif
}
