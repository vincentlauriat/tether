import Foundation
import TetherClient
import TetherCore

/// The Mac app's link to `tetherd` over the local socket (AD-3): connects, feeds `HostMenuModel`, and retries while
/// the host is down. It only dials the socket; it never creates the host's data directory.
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

    /// Called on the main actor after each `Welcome`, once the model holds the host's sessions.
    public var onConnected: (@MainActor (HostMenuModel) -> Void)?

    /// - Parameter reason: why the host is not running, when the app knows (Login Items state, launchd).
    public init(model: HostMenuModel, socketPath: String = HostLink.defaultSocketPath, appVersion: String,
                reason: @escaping @MainActor () -> String? = { nil }) {
        self.model = model
        self.socketPath = socketPath
        self.appVersion = appVersion
        self.reason = reason
    }

    public func start() {
        guard task == nil else { return }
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
        start()
    }

    /// `SessionCreate` through the live connection.
    public func createSession(argv: [String], cwd: String?, name: String?) async throws -> SessionInfo {
        guard let connection else { throw HostConnectionError.notConnected }
        return try await connection.createSession(argv: argv, cwd: cwd, name: name)
    }

    private func connectOnce() async {
        let connection = HostConnection(appVersion: appVersion)
        let events = connection.events
        do {
            let welcome = try await connection.connect(socketPath: socketPath)
            self.connection = connection
            model.receive(.welcome(welcome))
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
            model.receive(event)
            if case .disconnected = event { break }
        }
        if self.connection === connection { self.connection = nil }
        await connection.disconnect()
    }
}
