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

    /// - Parameter reason: why the host is not running, when the app knows (Login Items state, launchd).
    public init(model: HostMenuModel, socketPath: String = HostLink.defaultSocketPath, appVersion: String,
                reason: @escaping @MainActor () -> String? = { nil }) {
        self.model = model
        self.socketPath = socketPath
        self.appVersion = appVersion
        self.reason = reason
        (commands, commandsContinuation) = AsyncStream.makeStream()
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

    // MARK: - Connection

    private func connectOnce() async {
        let connection = HostConnection(appVersion: appVersion)
        let events = connection.events
        do {
            let welcome = try await connection.connect(socketPath: socketPath)
            self.connection = connection
            model.receive(.welcome(welcome))
            reattachTerminals(sessions: welcome.sessions)
            onConnected?(model)
            if let devices = try? await connection.listDevices() {
                model.pairedDeviceCount = devices.count
            }
        } catch {
            model.hostUnavailable(reason: reason())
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
    public var deviceID: String? { "local" }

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
