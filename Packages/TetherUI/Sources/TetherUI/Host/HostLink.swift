import Foundation
import TetherClient
import TetherCore

/// The Mac app's link to `tetherd` over the local socket (AD-3): connects, feeds `HostMenuModel`, routes each
/// session's stream to its open terminal windows, and retries while the host is down. It only dials the socket;
/// it never creates the host's data directory.
@MainActor
public final class HostLink {
    /// `~/Library/Application Support/Tether/tetherd.sock` (the path is computed, nothing is created).
    public static var defaultSocketPath: String {
        URL.applicationSupportDirectory.appending(path: "Tether/tetherd.sock").path(percentEncoded: false)
    }

    /// Wait between connection attempts while the host is unreachable.
    public static let retryInterval: Duration = .seconds(2)

    public let model: HostMenuModel
    /// The host's approvals as the Mac sees them (epic-multi-agent-cockpit story 2): it answers as the device `local`,
    /// which the host sends every `ApprovalRequest` to.
    public let inbox: ApprovalInboxModel
    public let socketPath: String
    public let appVersion: String
    private let reason: @MainActor () -> String?
    private var connection: HostConnection?
    private var task: Task<Void, Never>?
    /// Open terminal windows by session; a window registers on open and leaves on close.
    private var terminals: [WireID: TerminalSessionModel] = [:]
    /// Calls to the connection, in the order the windows made them (input bytes must not reorder).
    private let commands: AsyncStream<@Sendable (HostConnection) async -> Void>
    private let commandsContinuation: AsyncStream<@Sendable (HostConnection) async -> Void>.Continuation
    private var commandTask: Task<Void, Never>?

    /// Called on the main actor after each `Welcome`, once the model holds the host's sessions.
    public var onConnected: (@MainActor (HostMenuModel) -> Void)?
    /// Called for each `ApprovalRequest` that opens a new card (the Mac's notification when the cockpit is closed).
    public var onApprovalRaised: (@MainActor (ApprovalCardModel) -> Void)?
    /// Called with the `request_id` of each Approval the host resolved (its notification goes away).
    public var onApprovalEnded: (@MainActor (WireID) -> Void)?
    /// The last `ev_seq` this app saw: the next `Hello.ev_ack` is the one after it, so the host replays what was
    /// missed (approval history included); `nil` until the first event, when `ev_ack` 0 asks for the whole ring.
    public private(set) var lastEventSeq: UInt64?
    /// The session whose terminal window is key (`host.session_focus`), re-sent after each `Welcome`.
    private var focusedSession: WireID?

    /// - Parameter reason: why the host is not running, when the app knows (Login Items state, launchd).
    /// - Parameter hostName: the Mac's name until `Welcome.host_name` says otherwise ("Waiting for {host}…").
    public init(model: HostMenuModel, socketPath: String = HostLink.defaultSocketPath, appVersion: String,
                hostName: String = "this Mac", reason: @escaping @MainActor () -> String? = { nil }) {
        self.model = model
        self.socketPath = socketPath
        self.appVersion = appVersion
        self.reason = reason
        let relay = ApprovalRelay()
        inbox = ApprovalInboxModel(deviceID: ConnectionDevice.local, hostName: hostName, sender: relay,
                                   connected: false)
        (commands, commandsContinuation) = AsyncStream.makeStream()
        relay.link = self
        model.approvalsPending = { [inbox] in inbox.pendingCount > 0 }
    }

    public var isConnected: Bool { connection != nil }

    public func start() {
        guard task == nil else { return }
        if commandTask == nil {
            let commands = commands
            commandTask = Task { [weak self] in
                for await command in commands {
                    guard let connection = self?.connection else { continue }
                    await command(connection)
                }
            }
        }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.connectOnce()
                try? await Task.sleep(for: Self.retryInterval)
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        if let connection { Task { await connection.disconnect() } }
        connection = nil
    }

    /// Drops the connection and dials again now (after Start host or a re-registration).
    public func reconnect() {
        stop()
        model.receive(.disconnected)
        inbox.receive(.disconnected)
        for terminal in terminals.values { terminal.connectionLost() }
        start()
    }

    /// `SessionCreate` through the live connection.
    public func createSession(argv: [String], cwd: String?, name: String?) async throws -> SessionInfo {
        guard let connection else { throw HostConnectionError.notConnected }
        return try await connection.createSession(argv: argv, cwd: cwd, name: name)
    }

    /// `SessionKill` (cockpit Terminate session, after the owner confirmed).
    public func killSession(_ sessionID: WireID) {
        enqueue { try? await $0.kill(sessionID) }
    }

    /// `host.session_focus`: a session's terminal window became key (`true`) or stopped being key (`false`). While
    /// it is key the host keeps that session's permission requests on the Mac's own prompt (AD-10).
    public func setSessionFocus(_ sessionID: WireID, focused: Bool) {
        if focused {
            focusedSession = sessionID
        } else if focusedSession == sessionID {
            focusedSession = nil
        }
        enqueue { try? await $0.setSessionFocus(sessionID, focused: focused) }
    }

    /// The owner's answer, straight to the connection (not through the command queue, which drops calls while
    /// disconnected): a failure throws, so the card offers Retry.
    func sendApprovalAnswer(_ answer: ApprovalAnswer) async throws {
        guard let connection else { throw HostConnectionError.notConnected }
        try await connection.answerApproval(answer)
    }

    // MARK: - Pairing (story 1.9)

    public func issuePairingCode() async throws -> PairingCode {
        guard let connection else { throw HostConnectionError.notConnected }
        let issued = try await connection.issuePairingCode()
        return PairingCode(uri: issued.uri, expiresAt: Date(timeIntervalSince1970: Double(issued.expiresAt) / 1000))
    }

    public func cancelPairingCode() async throws {
        guard let connection else { throw HostConnectionError.notConnected }
        try await connection.cancelPairingCode()
    }

    public func pairedDevices() async throws -> [PairedDeviceRow] {
        guard let connection else { throw HostConnectionError.notConnected }
        let devices = try await connection.listDevices()
        model.pairedDeviceCount = devices.count
        return devices.map {
            PairedDeviceRow(id: $0.deviceID, name: $0.name,
                            pairedAt: Date(timeIntervalSince1970: Double($0.pairedAt) / 1000))
        }
    }

    public func revokeDevice(_ id: String) async throws {
        guard let connection else { throw HostConnectionError.notConnected }
        try await connection.revokeDevice(id)
    }

    // MARK: - Push key (E03 story 4)

    /// `host.key_import`: the owner's APNs key goes to tetherd, which keeps it only in its Keychain.
    public func importAPNsKey(keyID: String, teamID: String, privateKeyPEM: String) async throws {
        guard let connection else { throw HostConnectionError.notConnected }
        try await connection.importAPNsKey(keyID: keyID, teamID: teamID, privateKeyPEM: privateKeyPEM)
    }

    /// `host.push_status_get`.
    public func pushStatus() async throws -> HostPushStatus {
        guard let connection else { throw HostConnectionError.notConnected }
        return try await connection.pushStatus()
    }

    // MARK: - Connection

    private func connectOnce() async {
        let connection = HostConnection(appVersion: appVersion)
        let events = connection.events
        do {
            let welcome = try await connection.connect(socketPath: socketPath,
                                                       evAck: lastEventSeq.map { $0 + 1 } ?? 0)
            self.connection = connection
            model.receive(.welcome(welcome))
            inbox.receive(.welcome(welcome))
            reattachTerminals(sessions: welcome.sessions)
            if let focusedSession {
                // The host forgets focus when this link drops: say it again.
                enqueue { try? await $0.setSessionFocus(focusedSession, focused: true) }
            }
            onConnected?(model)
            if let devices = try? await connection.listDevices() {
                model.pairedDeviceCount = devices.count
            }
        } catch {
            model.hostUnavailable(reason: reason())
            inbox.hostUnavailable()
            return
        }
        for await event in events {
            if Task.isCancelled { break }
            if case .welcome = event { continue }
            route(event)
            if case .disconnected = event { break }
        }
        if self.connection === connection { self.connection = nil }
        await connection.disconnect()
    }

    private func route(_ event: ClientEvent) {
        routeApprovals(event)
        switch event {
        case .replay(let id, _, _), .output(let id, _, _), .snapshotChunk(let id, _):
            terminals[id]?.receive(event)
        case .snapshotBegin(let begin):
            terminals[begin.sessionID]?.receive(event)
        case .sessionUpdate(let update):
            model.receive(event)
            terminals[update.sessionID]?.receive(event)
        case .sessionList(let sessions):
            model.receive(event)
            for (id, terminal) in terminals {
                terminal.refresh(sessions.first { $0.sessionID == id })
            }
        case .error(let error):
            model.receive(event)
            if let ref = error.ref, let id = WireID(string: ref) { terminals[id]?.receive(event) }
        case .disconnected:
            model.receive(event)
            for terminal in terminals.values { terminal.connectionLost() }
        default:
            model.receive(event)
        }
    }

    /// Approval traffic (requests, resolutions, approval events, `approval.not_pending`) and the connection state reach
    /// the inbox; every `Event` advances the `ev_ack` cursor.
    private func routeApprovals(_ event: ClientEvent) {
        switch event {
        case .event(let message):
            lastEventSeq = max(lastEventSeq ?? 0, message.evSeq)
        case .approvalRequest(let request):
            let isNew = inbox.card(request.requestID) == nil
            inbox.receive(event)
            if isNew, let card = inbox.card(request.requestID) { onApprovalRaised?(card) }
            return
        case .approvalResolved(let resolved):
            inbox.receive(event)
            onApprovalEnded?(resolved.requestID)
            return
        case .error, .disconnected:
            break
        default:
            return
        }
        inbox.receive(event)
    }

    /// After a `Welcome`, every open window starts over from offset 0 on the new connection.
    private func reattachTerminals(sessions: [SessionInfo]) {
        for (id, terminal) in terminals {
            let info = sessions.first { $0.sessionID == id }
            terminal.refresh(info)
            guard info != nil else { continue }
            terminal.willAttach()
            enqueue { try? await $0.attach(id, from: 0) }
        }
    }

    private func enqueue(_ command: @escaping @Sendable (HostConnection) async -> Void) {
        guard connection != nil else { return }
        commandsContinuation.yield(command)
    }
}

extension HostLink: TerminalSessionControl {
    /// The Mac app speaks over the Unix socket, which the host knows as the device `local` (AD-3).
    public var deviceID: String? { ConnectionDevice.local }

    public func attach(_ terminal: TerminalSessionModel) {
        let id = terminal.sessionID
        terminals[id] = terminal
        terminal.willAttach()
        guard connection != nil else {
            terminal.connectionLost()
            return
        }
        enqueue { try? await $0.attach(id, from: 0) }
    }

    public func detach(_ terminal: TerminalSessionModel) {
        let id = terminal.sessionID
        guard terminals[id] === terminal else { return }
        terminals[id] = nil
        enqueue { try? await $0.detach(id) }
    }

    public func sendInput(_ bytes: [UInt8], to sessionID: WireID) {
        let data = Data(bytes)
        enqueue { await $0.send(input: data, to: sessionID) }
    }

    public func resize(_ sessionID: WireID, columns: Int, rows: Int) {
        let cols = UInt16(clamping: columns), rows = UInt16(clamping: rows)
        enqueue { try? await $0.resize(sessionID, cols: cols, rows: rows) }
    }
}

/// The device id the host gives the Mac's Unix-socket connection (AD-3).
enum ConnectionDevice {
    static let local = "local"
}

/// Hands the inbox's answers to the link (the inbox exists before the link finishes initialising).
@MainActor
final class ApprovalRelay: ApprovalAnswering {
    weak var link: HostLink?

    nonisolated func sendApprovalAnswer(_ answer: ApprovalAnswer) async throws {
        try await send(answer)
    }

    private func send(_ answer: ApprovalAnswer) async throws {
        guard let link else { throw HostConnectionError.notConnected }
        try await link.sendApprovalAnswer(answer)
    }
}

/// `PairingControl` over the host link, for the pairing panel and Settings → Devices.
public struct HostLinkPairingControl: PairingControl {
    private let link: HostLink

    public init(link: HostLink) {
        self.link = link
    }

    public func issuePairingCode() async throws -> PairingCode { try await link.issuePairingCode() }
    public func cancelPairingCode() async throws { try await link.cancelPairingCode() }
    public func pairedDevices() async throws -> [PairedDeviceRow] { try await link.pairedDevices() }
    public func revokeDevice(_ id: String) async throws { try await link.revokeDevice(id) }
}

/// The Settings → Notifications push row over the local link.
public struct HostLinkPushKeyControl: PushKeyControl {
    private let link: HostLink

    public init(link: HostLink) {
        self.link = link
    }

    public func importKey(keyID: String, teamID: String, privateKeyPEM: String) async throws {
        try await link.importAPNsKey(keyID: keyID, teamID: teamID, privateKeyPEM: privateKeyPEM)
    }

    public func status() async throws -> HostPushStatus { try await link.pushStatus() }
}
