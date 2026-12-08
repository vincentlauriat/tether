import Foundation
import TetherHost

/// The enclosing Tether.app's `CFBundleVersion` (tetherd ships as `Tether.app/Contents/MacOS/tetherd`), which the
/// Mac app compares with its own to gate daemon restarts on update (AD-4). "0" when run outside the bundle.
func appBuildVersion() -> String {
    let executable = Bundle.main.executableURL ?? URL(filePath: CommandLine.arguments[0])
    let infoPlist = executable.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Info.plist")
    guard let info = NSDictionary(contentsOf: infoPlist), let version = info["CFBundleVersion"] as? String else {
        return "0"
    }
    return version
}

// `tetherd hooks status|install|uninstall …`: Tether's Claude Code hooks (E03 story 2, hook-api-v1.md §5). The Mac
// app runs this to show and change them; it cannot link TetherHost itself.
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "hooks" {
    let io = HookInstallerCLI.IO(
        out: { print($0) },
        err: { FileHandle.standardError.write(Data(($0.hasSuffix(" ") ? $0 : $0 + "\n").utf8)) },
        readLine: { Swift.readLine() },
        isTerminal: isatty(STDIN_FILENO) == 1)
    exit(HookInstallerCLI.run(Array(CommandLine.arguments.dropFirst(2)),
                              environment: ProcessInfo.processInfo.environment, io: io))
}

// `tetherd pair|devices|revoke`: pair from a terminal, as on the Linux host; over SSH, a Mac pairs with no one at
// its screen. Run as `/Applications/TetherMac.app/Contents/MacOS/tetherd pair`.
if CommandLine.arguments.count > 1, HostControlCLI.handles(CommandLine.arguments[1]) {
    exit(await HostControlCLI.run(Array(CommandLine.arguments.dropFirst())))
}

let options: HostDaemon.Options
do {
    options = try HostDaemon.Options.parse(Array(CommandLine.arguments.dropFirst()), hostVersion: appBuildVersion())
} catch {
    FileHandle.standardError.write(Data("tetherd: \(error.message)\n\(HostDaemon.Options.usage)\n".utf8))
    exit(HostDaemon.usageExitCode)
}
exit(await HostDaemon.run(options))
