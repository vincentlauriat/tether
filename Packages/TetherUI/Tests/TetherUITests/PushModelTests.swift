import Foundation
import Synchronization
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

/// A scripted host for the Mac's push row.
final class FakePushControl: PushKeyControl {
    private let state = Mutex<(status: HostPushStatus.State, keyID: String?, imports: [String], refuse: ProtocolError?,
                               down: Bool)>((.notConfigured, nil, [], nil, false))

    func set(_ status: HostPushStatus.State, keyID: String? = nil) { state.withLock { $0.status = status; $0.keyID = keyID } }
    func refuseNext(_ error: ProtocolError?) { state.withLock { $0.refuse = error } }
    func goDown() { state.withLock { $0.down = true } }
    var imports: [String] { state.withLock { $0.imports } }

    func importKey(keyID: String, teamID: String, privateKeyPEM: String) async throws {
        try state.withLock { state in
            if let error = state.refuse { state.refuse = nil; throw HostConnectionError.rejected(error) }
            state.imports.append("\(teamID)/\(keyID)/\(privateKeyPEM.count)")
            state.status = .ready
            state.keyID = keyID
        }
    }

    func status() async throws -> HostPushStatus {
        try state.withLock { state in
            if state.down { throw HostConnectionError.notConnected }
            return HostPushStatus(requestID: WireID.makeV7(), state: state.status, keyID: state.keyID,
                                  teamID: state.keyID == nil ? nil : "TEAM123456")
        }
    }
}

@MainActor @Suite struct PushKeyModelTests {
    static let pem = "-----BEGIN PRIVATE KEY-----\nMIGT\n-----END PRIVATE KEY-----\n"

    private func model(_ control: FakePushControl, file: String = pem) -> PushKeyModel {
        PushKeyModel(control: control, readFile: { _ in file })
    }

    // AC1: import → "Push ready", and the state is read back from the host (a relaunched app).
    @Test func importShowsPushReadyAndARelaunchReadsItBack() async {
        let control = FakePushControl()
        let row = model(control)
        await row.refresh()
        #expect(row.state == .notConfigured)
        #expect(row.headline == "Push is not set up.")
        #expect(!row.canImport)
        row.teamID = "team123456"
        row.keyID = "KEY1234567"
        row.keyFile = URL(filePath: "/tmp/AuthKey_KEY1234567.p8")
        #expect(row.canImport)
        await row.importKey()
        #expect(control.imports == ["TEAM123456/KEY1234567/\(Self.pem.count)"], "ids upper-cased, the file's text sent")
        #expect(row.state == .ready(keyID: "KEY1234567", teamID: "TEAM123456"))
        #expect(row.headline == "Push ready")
        #expect(row.keyFile == nil && row.keyID.isEmpty && row.teamID.isEmpty, "the form clears")
        let relaunched = model(control)
        await relaunched.refresh()
        #expect(relaunched.state == .ready(keyID: "KEY1234567", teamID: "TEAM123456"))
    }

    @Test func aRefusedKeyIsAPlainSentenceAndNothingChanges() async {
        let control = FakePushControl()
        control.refuseNext(ProtocolError(code: TetherError.pushKeyInvalid.wireCode, message: "not a P-256 key",
                                         fatal: false))
        let row = model(control)
        row.teamID = "TEAM123456"
        row.keyID = "KEY1234567"
        row.keyFile = URL(filePath: "/tmp/k.p8")
        await row.importKey()
        #expect(row.errorMessage == "That isn't a valid APNs key for this team and key id. Nothing was stored.")
        #expect(row.state == .notConfigured)
        #expect(row.keyFile != nil, "the form stays for a correction")
    }

    @Test func idsMustBeTenLettersOrDigits() {
        #expect(PushKeyModel.isAppleID("ABCDE12345"))
        #expect(!PushKeyModel.isAppleID("ABCDE1234"))
        #expect(!PushKeyModel.isAppleID("ABCDE-1234"))
    }

    @Test func rejectedAndHostDownRead() async {
        let control = FakePushControl()
        control.set(.rejected, keyID: "KEY1234567")
        let row = model(control)
        await row.refresh()
        #expect(row.state == .rejected(keyID: "KEY1234567"))
        control.goDown()
        await row.refresh()
        #expect(row.state == .unavailable)
    }
}

@MainActor @Suite struct PushRouteTests {
    @Test func theTokenIsLowercaseHexAndDebugIsSandbox() {
        #expect(PushDevice.hex(Data([0x00, 0xAB, 0x0F])) == "00ab0f")
        #expect(PushDevice.environment(debug: true) == .sandbox)
        #expect(PushDevice.environment(debug: false) == .production)
    }

    // AC6: the tapped alert's opaque ids, as push-payload.md §2 writes them.
    @Test func aTappedAlertPointsAtItsHostSessionAndRequest() {
        let session = WireID.makeV7(), request = WireID.makeV7()
        let info: [AnyHashable: Any] = [
            "aps": ["alert": ["body": "A session needs your approval"], "thread-id": "hostid22",
                    "interruption-level": "time-sensitive"],
            "tether": ["kind": "approval", "session_id": session.string, "request_id": request.string],
        ]
        #expect(PushRoute(userInfo: info) == PushRoute(hostID: "hostid22", kind: .approval, sessionID: session,
                                                       requestID: request))
        let input: [AnyHashable: Any] = ["aps": ["thread-id": "h"], "tether": ["kind": "input", "session_id": session.string]]
        #expect(PushRoute(userInfo: input)?.requestID == nil)
        #expect(PushRoute(userInfo: ["aps": ["thread-id": "h"]]) == nil)
        #expect(PushRoute(userInfo: ["tether": ["session_id": session.string]]) == nil, "no host, no route")
    }

    @Test func aLinkReportsLiveOnWelcome() {
        let link = RemoteHostLink(hostID: "h1", name: "Mac")
        var live: [String] = []
        link.onLive = { live.append($0) }
        link.pushRegistration = PushRegister(token: "ab", environment: .sandbox, bundleID: "fr.lauriat.tether.ios")
        link.route(.welcome(Welcome(proto: 1, hostID: "h1", hostVersion: "1", sessions: [], evSeq: 0)))
        #expect(live == ["h1"])
    }
}
