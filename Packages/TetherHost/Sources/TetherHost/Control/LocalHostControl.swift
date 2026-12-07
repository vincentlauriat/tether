import Foundation
import TetherCore
import TetherTransport

/// The owner's host requests over the local socket, for a command line with no Mac app (the Linux host, E05):
/// `tetherd pair`, `tetherd devices`, `tetherd revoke`. One connection per call: `Hello`, then one `host.*` request
/// and its answer.
///
/// The local socket admits same-uid peers only (AD-3), so these calls work for the user who runs `tetherd`.
public enum LocalHostControl {
    public enum ControlError: Error, Sendable, Equatable, CustomStringConvertible {
        /// No daemon answers on the socket.
        case unreachable(String)
        /// The host answered with an `Error` frame.
        case refused(code: String, message: String)
        /// No answer in time, or the connection closed first.
        case noAnswer

        public var description: String {
            switch self {
            case .unreachable(let detail): "tetherd is not running here (\(detail))"
            case .refused(let code, let message): "the host refused: \(message) (\(code))"
            case .noAnswer: "the host did not answer"
            }
        }
    }

    /// `host.pairing_issue`: a fresh pairing code. The URI holds the one-time code: render it, never log it.
    public static func issuePairingCode(socketPath: String,
                                        timeout: Duration = .seconds(10)) async throws(ControlError) -> HostPairingIssued {
        let answer = try await request(socketPath: socketPath, timeout: timeout) { .hostPairingIssue(HostRequest(requestID: $0)) }
        guard case .hostPairingIssued(let issued) = answer else { throw .noAnswer }
        return issued
    }

    /// `host.pairing_cancel`: the live code stops working at once.
    public static func cancelPairingCode(socketPath: String, timeout: Duration = .seconds(10)) async throws(ControlError) {
        _ = try await request(socketPath: socketPath, timeout: timeout) { .hostPairingCancel(HostRequest(requestID: $0)) }
    }

    /// `host.device_list`: the paired devices.
    public static func listDevices(socketPath: String,
                                   timeout: Duration = .seconds(10)) async throws(ControlError) -> [PairedDeviceInfo] {
        let answer = try await request(socketPath: socketPath, timeout: timeout) { .hostDeviceList(HostRequest(requestID: $0)) }
        guard case .hostDevices(let devices) = answer else { throw .noAnswer }
        return devices.devices
    }

    /// `host.device_revoke`: deletes the pairing and closes the device's connections.
    public static func revokeDevice(_ deviceID: String, socketPath: String,
                                    timeout: Duration = .seconds(10)) async throws(ControlError) {
        _ = try await request(socketPath: socketPath, timeout: timeout) {
            .hostDeviceRevoke(HostDeviceRevoke(requestID: $0, deviceID: deviceID))
        }
    }

    // MARK: - One exchange

    static func request(socketPath: String, timeout: Duration,
                        _ make: (WireID) -> TSPMessage) async throws(ControlError) -> TSPMessage {
        let socket: UnixSocketConnection
        do {
            socket = try UnixSocketConnection.connect(path: socketPath)
        } catch {
            throw .unreachable("\(error)")
        }
        defer { socket.close() }
        // A socket path in a shared directory could be squatted: only our own tetherd may hand out a pairing code.
        guard socket.peerUID == getuid() else { throw .unreachable("the socket is not served by this user's tetherd") }
        let requestID = WireID.makeV7()
        let requestMessage = make(requestID)
        let outcome = await withTaskGroup(of: Result<TSPMessage, ControlError>?.self) { group in
            group.addTask {
                do {
                    try await socket.write(TSPMessage.hello(Hello(
                        protoMin: VersionNegotiation.current, protoMax: VersionNegotiation.current,
                        deviceID: "local", appVersion: "tetherd-cli")).encodedFrame())
                } catch {
                    return .failure(.unreachable("\(error)"))
                }
                var decoder = FrameDecoder()
                var welcomed = false
                while let bytes = await socket.read() {
                    decoder.append(bytes)
                    do {
                        while let message = try decoder.next() {
                            switch message {
                            case .welcome:
                                guard !welcomed else { continue }
                                welcomed = true
                                try await socket.write(requestMessage.encodedFrame())
                            case .error(let error) where error.fatal || error.ref == requestID.string:
                                return .failure(.refused(code: error.code, message: error.message))
                            case .hostPairingIssued(let answer) where answer.requestID == requestID:
                                return .success(message)
                            case .hostDevices(let answer) where answer.requestID == requestID:
                                return .success(message)
                            case .hostOK(let answer) where answer.requestID == requestID:
                                return .success(message)
                            default:
                                continue
                            }
                        }
                    } catch {
                        return .failure(.noAnswer)
                    }
                }
                return .failure(.noAnswer)
            }
            group.addTask {
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return nil
                }
                // The group waits for the reader: closing the socket ends its `read()`.
                socket.close()
                return .failure(.noAnswer)
            }
            defer { group.cancelAll() }
            while let next = await group.next() {
                if let next { return next }
            }
            return .failure(.noAnswer)
        }
        return try outcome.get()
    }
}
