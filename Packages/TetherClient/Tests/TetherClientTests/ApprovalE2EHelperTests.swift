import Foundation
import Synchronization
import Testing
import TetherCore
@testable import TetherClient

/// The phone half of `Scripts/e2e-mac-approvals.sh` (epic-multi-agent-cockpit story 2): runs only when
/// `TETHER_E2E_PHONE_DIR` names the harness's working folder and `TETHER_E2E_SOCKET` the smoke `tetherd`'s socket.
///
/// It pairs a "Test iPhone" with that host (a code issued over the socket, an in-memory identity, the pairing store in
/// the harness folder), connects over mutual TLS like the iPhone app, and stays connected, so the host has a remote
/// device and raises Approvals (AD-10). It writes `phone-ready`, then keeps `phone.json` (the requests, resolutions
/// and `approval.not_pending` refusals it received) and answers `phone-command` (`approve|deny <request_id>`, with the
/// request's nonce) until `phone-stop` appears.
@Suite(.serialized, .timeLimit(.minutes(5)))
struct ApprovalE2EHelperTests {
    static let environment = ProcessInfo.processInfo.environment
    static let folder = environment["TETHER_E2E_PHONE_DIR"]

    @Test(.enabled(if: folder != nil && environment["TETHER_E2E_SOCKET"] != nil,
                   "set TETHER_E2E_PHONE_DIR and TETHER_E2E_SOCKET (Scripts/e2e-mac-approvals.sh)"))
    func actAsAPairedPhone() async throws {
        let dir = URL(filePath: try #require(Self.folder), directoryHint: .isDirectory)
        let mac = HostConnection(appVersion: "e2e")
        try await mac.connect(socketPath: try #require(Self.environment["TETHER_E2E_SOCKET"]))
        let uri = try await mac.issuePairingCode().uri
        await mac.disconnect()

        let secrets = InMemorySecretStore()
        let identity = try DeviceIdentity.loadOrCreate(store: secrets)
        let store = PairedHostStore(secrets: secrets, directory: dir.appending(path: "phone-store"))
        let paired = try await DevicePairing(identity: identity, store: store, deviceName: "Test iPhone").pair(uri: uri)
        let phone = HostConnection(appVersion: "e2e")
        try await phone.connect(to: paired, pin: try #require(try store.pin(for: paired.hostID)), identity: identity)
        defer { Task { await phone.disconnect() } }

        let log = PhoneLog(file: dir.appending(path: "phone.json"))
        let watch = Task { for await event in phone.events { log.note(event) } }
        defer { watch.cancel() }
        try Data(identity.id.utf8).write(to: dir.appending(path: "phone-ready"), options: [.atomic])

        let command = dir.appending(path: "phone-command")
        let stop = dir.appending(path: "phone-stop")
        let deadline = ContinuousClock.now + .seconds(280)
        while !FileManager.default.fileExists(atPath: stop.path(percentEncoded: false)), ContinuousClock.now < deadline {
            if let text = try? String(contentsOf: command, encoding: .utf8) {
                try? FileManager.default.removeItem(at: command)
                let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
                if words.count == 2, let request = log.request(words[1]) {
                    let decision: ApprovalDecision = words[0] == "approve" ? .approve : .deny
                    try await phone.answerApproval(ApprovalAnswer(requestID: request.requestID, nonce: request.nonce,
                                                                  decision: decision, sessionID: request.sessionID))
                    log.answered(request.requestID)
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        print("e2e-phone: OK")
    }
}

/// What the phone received, written as JSON after each change.
final class PhoneLog: Sendable {
    private struct State {
        var requests: [ApprovalRequest] = []
        var resolved: [[String: String]] = []
        var notPending: [String] = []
        var answered: [String] = []
    }

    private let file: URL
    private let state = Mutex(State())

    init(file: URL) {
        self.file = file
        write(State())
    }

    func request(_ id: String) -> ApprovalRequest? {
        state.withLock { $0.requests.first { $0.requestID.string == id } }
    }

    func note(_ event: ClientEvent) {
        let snapshot: State? = state.withLock { state in
            switch event {
            case .approvalRequest(let request) where !state.requests.contains(where: { $0.requestID == request.requestID }):
                state.requests.append(request)
            case .approvalResolved(let resolved):
                state.resolved.append(["request_id": resolved.requestID.string, "outcome": resolved.outcome.rawValue,
                                       "resolved_by": resolved.resolvedBy ?? "",
                                       "resolved_by_name": resolved.resolvedByName ?? ""])
            case .error(let error) where error.code == TetherError.approvalNotPending.wireCode:
                state.notPending.append(error.ref ?? "")
            default:
                return nil
            }
            return state
        }
        if let snapshot { write(snapshot) }
    }

    func answered(_ id: WireID) {
        write(state.withLock { $0.answered.append(id.string); return $0 })
    }

    private func write(_ state: State) {
        let object: [String: Any] = [
            "requests": state.requests.map { ["request_id": $0.requestID.string, "tool": $0.tool,
                                              "session_id": $0.sessionID.string] },
            "resolved": state.resolved, "not_pending": state.notPending, "answered": state.answered,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) {
            try? data.write(to: file, options: [.atomic])
        }
    }
}
