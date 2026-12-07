#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import TetherHost

// Shows, installs and removes Tether's Claude Code hooks; see `HookInstallerCLI`.
let io = HookInstallerCLI.IO(
    out: { print($0) },
    err: { FileHandle.standardError.write(Data(($0.hasSuffix(" ") ? $0 : $0 + "\n").utf8)) },
    readLine: { Swift.readLine() },
    isTerminal: isatty(STDIN_FILENO) == 1
)
exit(HookInstallerCLI.run(Array(CommandLine.arguments.dropFirst()), environment: ProcessInfo.processInfo.environment, io: io))
