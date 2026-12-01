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

let options: HostDaemon.Options
do {
    options = try HostDaemon.Options.parse(Array(CommandLine.arguments.dropFirst()), hostVersion: appBuildVersion())
} catch {
    FileHandle.standardError.write(Data("tetherd: \(error.message)\n\(HostDaemon.Options.usage)\n".utf8))
    exit(HostDaemon.usageExitCode)
}
exit(await HostDaemon.run(options))
