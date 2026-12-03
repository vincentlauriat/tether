import Foundation
import TetherCore

/// The `tether-hooks` command line, which the Mac app and `tetherd` call to show, install and remove Tether's
/// Claude Code hooks (story 3.2; `docs/contracts/hook-api-v1.md` §5).
///
/// ```
/// tether-hooks status    [--settings-path P] [--port N] [--json]
/// tether-hooks install   [--settings-path P] [--port N] [--json] [--dry-run | --yes [--if-sha256 H]]
/// tether-hooks uninstall [--settings-path P] [--port N] [--json] [--dry-run | --yes [--if-sha256 H]]
/// ```
///
/// `install` and `uninstall` print the diff first and write only after `--yes` or a `y` typed on a terminal.
/// A caller that shows the diff of a `--dry-run --json` passes its `original_sha256` back with `--if-sha256`, so
/// the write happens only on the file the owner reviewed (exit 3 otherwise).
/// The settings file is `--settings-path`, else `$CLAUDE_CONFIG_DIR/settings.json`, else `~/.claude/settings.json`.
/// `--port` is the port of the earlier loopback-TCP hooks (7342 by default): their entries are recognized so that
/// `install` replaces them and `uninstall` removes them.
public enum HookInstallerCLI {
    public enum ExitCode: Int32 {
        case ok = 0
        /// The edit was shown but not confirmed, so nothing was written.
        case notConfirmed = 1
        /// The settings file is not JSON or not shaped like settings, or the edit failed its check.
        case refused = 2
        /// The file changed while it was being edited.
        case concurrentModification = 3
        case ioError = 4
        case usage = 64
    }

    public struct IO {
        public var out: (String) -> Void
        public var err: (String) -> Void
        public var readLine: () -> String?
        public var isTerminal: Bool

        public init(out: @escaping (String) -> Void, err: @escaping (String) -> Void,
                    readLine: @escaping () -> String?, isTerminal: Bool) {
            self.out = out
            self.err = err
            self.readLine = readLine
            self.isTerminal = isTerminal
        }
    }

    public static let usage = """
    usage: tether-hooks status|install|uninstall [--settings-path PATH] [--port N] [--json] [--dry-run | --yes [--if-sha256 HASH]]
    """

    public static func resolveSettingsURL(explicit: String?, environment: [String: String]) -> URL {
        if let explicit, !explicit.isEmpty { return URL(filePath: expandTilde(explicit, environment: environment)) }
        if let dir = environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            return URL(filePath: expandTilde(dir, environment: environment)).appending(path: "settings.json")
        }
        return URL(filePath: home(environment)).appending(path: ".claude/settings.json")
    }

    private static func home(_ environment: [String: String]) -> String {
        environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
    }

    private static func expandTilde(_ path: String, environment: [String: String]) -> String {
        if path == "~" { return home(environment) }
        if path.hasPrefix("~/") { return home(environment) + path.dropFirst(1) }
        return path
    }

    public static func run(_ arguments: [String], environment: [String: String], io: IO) -> Int32 {
        var args = arguments[...]
        guard let command = args.popFirst(), ["status", "install", "uninstall"].contains(command) else {
            io.err(usage)
            return ExitCode.usage.rawValue
        }
        var settingsPath: String?
        var port = TetherConstants.hookPort
        var json = false
        var dryRun = false
        var yes = false
        var expectedSHA256: String?
        while let arg = args.popFirst() {
            switch arg {
            case "--settings-path":
                guard let value = args.popFirst() else { return usageError("--settings-path needs a path", io) }
                settingsPath = value
            case "--port":
                guard let value = args.popFirst(), let n = UInt16(value), n > 0 else {
                    return usageError("--port needs a port number", io)
                }
                port = n
            case "--json": json = true
            case "--dry-run": dryRun = true
            case "--yes": yes = true
            case "--if-sha256":
                guard let value = args.popFirst(), !value.isEmpty else { return usageError("--if-sha256 needs a hash", io) }
                expectedSHA256 = value.lowercased()
            default: return usageError("unknown argument \(arg)", io)
            }
        }
        if dryRun, yes { return usageError("--dry-run and --yes exclude each other", io) }
        if expectedSHA256 != nil, !yes { return usageError("--if-sha256 goes with --yes", io) }
        if command == "status", dryRun || yes { return usageError("status takes no --dry-run or --yes", io) }

        let installer = ClaudeHookInstaller(settingsURL: resolveSettingsURL(explicit: settingsPath, environment: environment),
                                            legacyPort: port)
        do throws(ClaudeHookInstallerError) {
            if command == "status" {
                let status = try installer.status()
                if json {
                    io.out(encode(["settings_path": status.settingsPath, "file_exists": status.fileExists,
                                   "state": status.state.rawValue, "installed": status.installedEvents,
                                   "missing": status.missingEvents, "outdated": status.outdatedEvents]))
                } else {
                    let label = switch status.state {
                    case .installed: "installed"
                    case .partial where !status.outdatedEvents.isEmpty:
                        "outdated (install replaces: \(status.outdatedEvents.joined(separator: ", ")))"
                    case .partial: "partial (missing: \(status.missingEvents.joined(separator: ", ")))"
                    case .notInstalled: "not installed"
                    }
                    io.out("Claude Code hooks: \(label)\nSettings: \(status.settingsPath)")
                }
                return ExitCode.ok.rawValue
            }

            let change = command == "install" ? try installer.planInstall() : try installer.planUninstall()
            let path = change.fileURL.path(percentEncoded: false)
            if let expectedSHA256, expectedSHA256 != change.originalSHA256 {
                throw ClaudeHookInstallerError.concurrentModification(path)
            }
            if change.isNoOp {
                let message = command == "install" ? "Tether's hooks are already installed" : "No Tether hooks to remove"
                io.out(json ? encode(["settings_path": path, "action": command, "changed": false, "diff": "",
                                      "events": [String](), "written": false])
                            : "\(message) in \(path). Nothing to write.")
                return ExitCode.ok.rawValue
            }
            if !json { io.out(change.diff) }

            var confirmed = yes
            if !confirmed, !dryRun, io.isTerminal, !json {
                io.err("Write these changes to \(path)? A backup is made first. [y/N] ")
                confirmed = ["y", "yes"].contains(io.readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? "")
            }
            guard confirmed else {
                if json {
                    io.out(encode(["settings_path": path, "action": command, "changed": true, "diff": change.diff,
                                   "events": change.events, "written": false, "original_sha256": change.originalSHA256]))
                } else {
                    io.err(dryRun ? "Dry run: nothing written." : "Not written. Run again with --yes to write.")
                }
                return dryRun ? ExitCode.ok.rawValue : ExitCode.notConfirmed.rawValue
            }
            let result = try installer.apply(change)
            let backup = result.backupURL?.path(percentEncoded: false)
            if json {
                var object: [String: Any] = ["settings_path": path, "action": command, "changed": true,
                                             "diff": change.diff, "events": change.events, "written": result.written]
                if let backup { object["backup_path"] = backup }
                io.out(encode(object))
            } else {
                io.out("Wrote \(path)" + (backup.map { " (backup: \($0))" } ?? "") + ".")
            }
            return ExitCode.ok.rawValue
        } catch {
            let code: ExitCode = switch error {
            case .malformed, .unexpectedShape, .verificationFailed: .refused
            case .concurrentModification: .concurrentModification
            case .io: .ioError
            }
            if json {
                io.out(encode(["error": String(describing: code), "message": error.description]))
            } else {
                io.err(error.description)
            }
            return code.rawValue
        }
    }

    private static func usageError(_ message: String, _ io: IO) -> Int32 {
        io.err("tether-hooks: \(message)\n\(usage)")
        return ExitCode.usage.rawValue
    }

    private static func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
