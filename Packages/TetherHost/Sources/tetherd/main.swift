#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import TetherHost

// tetherd as a SwiftPM executable: the Linux host (E05), run by a systemd user unit. The Mac's tetherd is the Xcode
// target in Apps/tetherd, embedded in Tether.app and registered by the Mac app; both call the same `HostDaemon`.
//
//   tetherd [run] [options]      serve until SIGTERM (systemd stop) or SIGINT
//   tetherd pair                 issue a pairing code: QR in the terminal (qrencode) and the tether://pair link
//   tetherd pair --cancel        withdraw the live code
//   tetherd devices              list paired devices
//   tetherd revoke DEVICE_ID     unpair a device and close its connections
//   tetherd hooks ...            Claude Code hooks (as on the Mac)

/// `Welcome.host_version`: the Mac app gates daemon restarts on it; a Linux host has no app, so it only labels builds.
let hostVersion = ProcessInfo.processInfo.environment["TETHER_HOST_VERSION"] ?? "0"

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("tetherd: \(message)\n".utf8))
    exit(code)
}

/// The local socket the running daemon serves: `--socket PATH`, else `<data dir>/tetherd.sock` (`--data-dir`,
/// `TETHER_DATA_DIR`, else the platform default).
func socketPath(_ arguments: [String]) -> String {
    let environment = ProcessInfo.processInfo.environment
    if let index = arguments.firstIndex(of: "--socket"), index + 1 < arguments.count { return arguments[index + 1] }
    var root = HostStorage.defaultRoot
    if let dir = environment["TETHER_DATA_DIR"], !dir.isEmpty { root = URL(filePath: dir, directoryHint: .isDirectory) }
    if let index = arguments.firstIndex(of: "--data-dir"), index + 1 < arguments.count {
        root = URL(filePath: arguments[index + 1], directoryHint: .isDirectory)
    }
    return root.appending(path: "tetherd.sock").path(percentEncoded: false)
}

/// The pairing link as a terminal QR code, through `qrencode` when it is installed; `false` otherwise.
func printQRCode(_ text: String) -> Bool {
    let candidates = ["/usr/bin/qrencode", "/usr/local/bin/qrencode", "/opt/homebrew/bin/qrencode"]
    guard let tool = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return false }
    let process = Process()
    process.executableURL = URL(filePath: tool)
    process.arguments = ["-t", "ansiutf8", "-m", "2", text]
    do {
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    } catch {
        return false
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first ?? "run"
let rest = Array(arguments.dropFirst())

switch command {
case "hooks":
    let io = HookInstallerCLI.IO(
        out: { print($0) },
        err: { FileHandle.standardError.write(Data(($0.hasSuffix(" ") ? $0 : $0 + "\n").utf8)) },
        readLine: { Swift.readLine() },
        isTerminal: isatty(STDIN_FILENO) == 1)
    exit(HookInstallerCLI.run(rest, environment: ProcessInfo.processInfo.environment, io: io))

case "pair":
    let path = socketPath(rest)
    do {
        if rest.contains("--cancel") {
            try await LocalHostControl.cancelPairingCode(socketPath: path)
            print("Pairing code withdrawn.")
            exit(0)
        }
        let issued = try await LocalHostControl.issuePairingCode(socketPath: path)
        let expiry = Date(timeIntervalSince1970: Double(issued.expiresAt) / 1000)
        print("Scan this code with Tether on the iPhone:\n")
        if !printQRCode(issued.uri) {
            print("(install qrencode to see a QR code here: sudo apt install qrencode)\n")
        }
        print("Or open this link on the iPhone:\n\(issued.uri)\n")
        print("The code is valid until \(expiry.formatted(date: .omitted, time: .standard)). "
              + "`tetherd pair --cancel` withdraws it.")
    } catch {
        fail(error.description)
    }

case "devices":
    do {
        let devices = try await LocalHostControl.listDevices(socketPath: socketPath(rest))
        if devices.isEmpty {
            print("No paired device. Run `tetherd pair`.")
        }
        for device in devices {
            let paired = Date(timeIntervalSince1970: Double(device.pairedAt) / 1000)
            print("\(device.deviceID)  \(device.name)  paired \(paired.formatted(date: .abbreviated, time: .shortened))")
        }
    } catch {
        fail(error.description)
    }

case "revoke":
    guard let deviceID = rest.first, !deviceID.hasPrefix("-") else { fail("usage: tetherd revoke DEVICE_ID", code: 64) }
    do {
        try await LocalHostControl.revokeDevice(deviceID, socketPath: socketPath(Array(rest.dropFirst())))
        print("Revoked \(deviceID).")
    } catch {
        fail(error.description)
    }

default:
    // `tetherd run [options]` or `tetherd [options]`: serve.
    #if !canImport(Darwin)
    // A write to a socket whose peer is gone must fail with EPIPE, not kill the daemon (Linux has no SO_NOSIGPIPE).
    signal(SIGPIPE, SIG_IGN)
    #endif
    let options: HostDaemon.Options
    do {
        options = try HostDaemon.Options.parse(command == "run" ? rest : arguments, hostVersion: hostVersion)
    } catch {
        fail("\(error.message)\n\(HostDaemon.Options.usage)", code: HostDaemon.usageExitCode)
    }
    if let problem = HostDaemon.listenProblem(options) {
        fail(problem, code: HostDaemon.usageExitCode)
    }
    exit(await HostDaemon.run(options))
}
