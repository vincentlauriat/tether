import Foundation

/// `tetherd pair|devices|revoke`: the owner's requests to the running daemon over its local socket. One implementation
/// for the Linux executable and the tetherd inside Tether.app, so a Mac reached over SSH pairs from the terminal:
///
///   tetherd pair [--cancel]      issue a pairing code (QR and tether://pair link), or withdraw the live one
///   tetherd devices              list paired devices
///   tetherd revoke DEVICE_ID     unpair a device and close its connections
///
/// Each takes `--socket PATH` or `--data-dir DIR` (else `TETHER_DATA_DIR`, else the platform default), to reach a
/// daemon run with those options.
public enum HostControlCLI {
    public struct IO: Sendable {
        public let out: @Sendable (String) -> Void
        public let err: @Sendable (String) -> Void
        public init(out: @escaping @Sendable (String) -> Void, err: @escaping @Sendable (String) -> Void) {
            self.out = out
            self.err = err
        }

        public static let standard = IO(out: { print($0) },
                                        err: { FileHandle.standardError.write(Data("tetherd: \($0)\n".utf8)) })
    }

    public static let usageExitCode: Int32 = 64

    /// Whether `command` (the first argument) is one of these, rather than options for serving.
    public static func handles(_ command: String) -> Bool {
        ["pair", "devices", "revoke"].contains(command)
    }

    /// Runs `arguments` (the command first) and returns the exit status.
    public static func run(_ arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment,
                           io: IO = .standard,
                           qrCode: (String) -> String? = TerminalQR.render) async -> Int32 {
        guard let command = arguments.first, handles(command) else {
            io.err("usage: tetherd pair [--cancel] | devices | revoke DEVICE_ID")
            return usageExitCode
        }
        let rest = Array(arguments.dropFirst())
        do {
            switch command {
            case "pair":
                let path = socketPath(rest, environment: environment)
                if rest.contains("--cancel") {
                    try await LocalHostControl.cancelPairingCode(socketPath: path)
                    io.out("Pairing code withdrawn.")
                    return 0
                }
                let issued = try await LocalHostControl.issuePairingCode(socketPath: path)
                let expiry = Date(timeIntervalSince1970: Double(issued.expiresAt) / 1000)
                io.out("Scan this code with Tether on the iPhone (Settings → Add host):\n")
                if let art = qrCode(issued.uri) {
                    io.out(art + "\n")
                } else {
                    #if os(Linux)
                    io.out("(no QR here: `sudo apt install qrencode` to see one)\n")
                    #else
                    io.out("(no QR here: install qrencode to see one)\n")
                    #endif
                }
                io.out("Or open this link on the iPhone:\n\(issued.uri)\n")
                io.out("The code is valid until \(expiry.formatted(date: .omitted, time: .standard)). "
                       + "`tetherd pair --cancel` withdraws it.")
            case "devices":
                let devices = try await LocalHostControl.listDevices(socketPath: socketPath(rest, environment: environment))
                if devices.isEmpty { io.out("No paired device. Run `tetherd pair`.") }
                for device in devices {
                    let paired = Date(timeIntervalSince1970: Double(device.pairedAt) / 1000)
                    io.out("\(device.deviceID)  \(device.name)  paired "
                           + paired.formatted(date: .abbreviated, time: .shortened))
                }
            default: // "revoke"
                guard let deviceID = rest.first, !deviceID.hasPrefix("-") else {
                    io.err("usage: tetherd revoke DEVICE_ID")
                    return usageExitCode
                }
                try await LocalHostControl.revokeDevice(
                    deviceID, socketPath: socketPath(Array(rest.dropFirst()), environment: environment))
                io.out("Revoked \(deviceID).")
            }
            return 0
        } catch {
            io.err(error.description)
            return 1
        }
    }

    /// `--socket PATH`, else `<data dir>/tetherd.sock`: `--data-dir`, `TETHER_DATA_DIR`, else the platform default.
    static func socketPath(_ arguments: [String], environment: [String: String]) -> String {
        if let index = arguments.firstIndex(of: "--socket"), index + 1 < arguments.count { return arguments[index + 1] }
        var root = HostStorage.defaultRoot
        if let dir = environment["TETHER_DATA_DIR"], !dir.isEmpty { root = URL(filePath: dir, directoryHint: .isDirectory) }
        if let index = arguments.firstIndex(of: "--data-dir"), index + 1 < arguments.count {
            root = URL(filePath: arguments[index + 1], directoryHint: .isDirectory)
        }
        return root.appending(path: "tetherd.sock").path(percentEncoded: false)
    }
}
