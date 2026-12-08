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

case "pair", "devices", "revoke":
    exit(await HostControlCLI.run(arguments))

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
