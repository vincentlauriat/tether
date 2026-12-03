import Foundation
import Observation

/// Runs the hook installer's command line (`tetherd hooks <arguments>`, `docs/contracts/hook-api-v1.md` §5) and
/// returns its exit status and standard output. The Mac app runs the bundled `tetherd`; tests use a fake.
public protocol HookCommandRunning: Sendable {
    func run(_ arguments: [String]) async -> HookCommandResult
}

public struct HookCommandResult: Sendable, Equatable {
    public var exitCode: Int32
    public var output: String
    /// Standard error, shown under Details when the output is not the installer's JSON.
    public var errorOutput: String

    public init(exitCode: Int32, output: String, errorOutput: String = "") {
        self.exitCode = exitCode
        self.output = output
        self.errorOutput = errorOutput
    }
}

/// A change the owner reviews before anything is written (story AC2): the exact diff of the settings file and the
/// hash of the bytes it was computed from, passed back with `--if-sha256` so only the reviewed file is written.
public struct HookChangeProposal: Sendable, Equatable, Identifiable {
    public enum Action: String, Sendable, Equatable {
        case install, uninstall
    }

    public var action: Action
    public var settingsPath: String
    public var diff: String
    public var events: [String]
    public var originalSHA256: String

    public var id: String { action.rawValue + originalSHA256 }

    public init(action: Action, settingsPath: String, diff: String, events: [String], originalSHA256: String) {
        self.action = action
        self.settingsPath = settingsPath
        self.diff = diff
        self.events = events
        self.originalSHA256 = originalSHA256
    }

    /// The sheet's title and confirm button.
    public var title: String {
        action == .install ? "Install Tether's Claude Code hooks?" : "Remove Tether's Claude Code hooks?"
    }

    public var confirmTitle: String { action == .install ? "Install" : "Remove" }

    /// The sheet's explanation. An install that also replaces earlier Tether entries (the loopback-HTTP hooks of
    /// before the hook socket) says so: the diff then removes lines as well as adding them.
    public var subtitle: String {
        let tail = "A backup is written first; nothing else in the file changes."
        switch action {
        case .uninstall:
            return "Tether removes these lines from \(settingsPath). \(tail)"
        case .install where replacesEarlierEntries:
            return "Tether replaces its earlier hook entries in \(settingsPath) with these lines. \(tail)"
        case .install:
            return "Tether adds these lines to \(settingsPath). \(tail)"
        }
    }

    /// Whether the diff removes lines (unified diff `-` lines, not the `---` header).
    var replacesEarlierEntries: Bool {
        diff.split(separator: "\n", omittingEmptySubsequences: true)
            .contains { $0.hasPrefix("-") && !$0.hasPrefix("---") }
    }
}

/// Settings → Agents, the Claude Code row (E03 story 2; EXPERIENCE.md#empty-and-error-states "Mac Agents settings"):
/// whether Tether's hooks are in the agent's settings file, Install / Remove through a reviewed diff, and a plain
/// error with Details. Every read and write goes through the installer's `--json` command line.
@MainActor @Observable
public final class ClaudeHooksModel {
    public enum State: Equatable, Sendable {
        case checking
        /// "Claude Code: approvals off. Install hook."
        case off
        /// Some of Tether's entries are there; Install adds the missing ones.
        case partial(missing: [String])
        /// Entries of an earlier Tether (loopback-TCP hooks) are there; Install replaces them.
        case outdated
        /// "Claude Code: approvals on."
        case on
        /// The settings file could not be read as settings (the failure says why).
        case unreadable
    }

    /// A failure shown under the row: a plain sentence and the installer's own message under Details.
    public struct Failure: Equatable, Sendable {
        public var message: String
        public var details: String
    }

    public private(set) var state: State = .checking
    /// The settings file the installer reads (`--settings-path`, else `$CLAUDE_CONFIG_DIR`, else `~/.claude`).
    public private(set) var settingsPath: String?
    /// The diff on display, waiting for the owner's confirmation.
    public var proposal: HookChangeProposal?
    public private(set) var failure: Failure?
    /// A command is running (buttons disabled).
    public private(set) var busy = false
    /// The last write's backup, "Backup: …" under the row.
    public private(set) var lastBackupPath: String?

    private let runner: any HookCommandRunning
    /// `--settings-path` / `--port` passed to every command (tests and the e2e point them at temp files).
    private let commonArguments: [String]

    public init(runner: any HookCommandRunning, settingsPath: String? = nil, port: UInt16? = nil) {
        self.runner = runner
        var arguments: [String] = []
        if let settingsPath { arguments += ["--settings-path", settingsPath] }
        if let port { arguments += ["--port", String(port)] }
        commonArguments = arguments
    }

    /// The row's headline (EXPERIENCE.md wording for "not installed").
    public var headline: String {
        switch state {
        case .checking: "Claude Code: checking…"
        case .off: "Claude Code: approvals off. Install hook."
        case .partial: "Claude Code: approvals partly set up. Install hook."
        case .outdated: "Claude Code: approvals need an update. Install hook."
        case .on: "Claude Code: approvals on."
        case .unreadable: "Claude Code: settings can't be read."
        }
    }

    /// The line under the headline.
    public var detail: String? {
        switch state {
        case .partial(let missing): "Missing: \(missing.joined(separator: ", "))."
        case .outdated: "Install replaces the hooks an earlier Tether added with the current ones."
        case .on: "Claude Code sends permission requests and session events to Tether."
        case .off: "Install adds Tether's entries to Claude Code's settings and keeps everything else."
        case .checking, .unreadable: nil
        }
    }

    /// Claude Code still carries the hooks an earlier Tether added (loopback TCP): until the owner installs the
    /// current ones, approvals do not reach Tether. The Mac app says so in the menu bar panel and once at launch.
    public var needsUpdate: Bool { state == .outdated }

    /// The menu bar panel's row while `needsUpdate`.
    public static let updateTitle = "Claude Code hooks need an update"
    /// The launch alert while `needsUpdate`.
    public static let updateMessage = "Claude Code's settings still carry the hooks an earlier Tether added. Until "
        + "you install the current ones, Claude Code's approvals do not reach Tether. Review the change first: "
        + "nothing is written before you confirm."
    /// The launch alert's action: opens Settings → Agents on the install diff.
    public static let updateAction = "Review update…"

    /// The alert's and the panel row's action: the install diff, for the owner to review. Nothing is written here.
    public func reviewUpdate() async {
        await prepare(.install)
    }

    public var canInstall: Bool {
        switch state {
        case .off, .partial, .outdated, .unreadable: !busy
        default: false
        }
    }

    public var canRemove: Bool {
        switch state {
        case .on, .partial, .outdated: !busy
        default: false
        }
    }

    /// Reads the hooks' state (`status --json`).
    public func refresh() async {
        busy = true
        defer { busy = false }
        let result = await runner.run(["status", "--json"] + commonArguments)
        guard let object = Self.object(result.output), result.exitCode == 0, let raw = object["state"] as? String else {
            fail(result, message: "Tether couldn't read Claude Code's settings.")
            state = .unreadable
            return
        }
        failure = nil
        settingsPath = object["settings_path"] as? String
        switch raw {
        case "installed": state = .on
        case "partial" where !(object["outdated"] as? [String] ?? []).isEmpty: state = .outdated
        case "partial": state = .partial(missing: object["missing"] as? [String] ?? [])
        default: state = .off
        }
    }

    /// Install or Remove: a dry run whose diff the owner reviews (story AC2). Nothing is written here.
    public func prepare(_ action: HookChangeProposal.Action) async {
        busy = true
        defer { busy = false }
        let result = await runner.run([action.rawValue, "--dry-run", "--json"] + commonArguments)
        guard result.exitCode == 0, let object = Self.object(result.output), object["error"] == nil else {
            fail(result, message: Self.refusal(action))
            return
        }
        failure = nil
        guard object["changed"] as? Bool == true, let sha = object["original_sha256"] as? String,
              let diff = object["diff"] as? String else {
            // Nothing to write: the file already says what the owner asked for.
            await refresh()
            return
        }
        proposal = HookChangeProposal(action: action, settingsPath: object["settings_path"] as? String ?? "",
                                      diff: diff, events: object["events"] as? [String] ?? [],
                                      originalSHA256: sha)
    }

    /// The owner confirmed the diff on display: writes exactly that change, only if the file is still the one he
    /// reviewed (`--if-sha256`).
    public func confirm() async {
        guard let proposal else { return }
        self.proposal = nil
        busy = true
        let result = await runner.run([proposal.action.rawValue, "--yes", "--if-sha256", proposal.originalSHA256,
                                       "--json"] + commonArguments)
        busy = false
        if result.exitCode == 0, let object = Self.object(result.output), object["error"] == nil {
            failure = nil
            lastBackupPath = object["backup_path"] as? String
        } else if result.exitCode == 3 {
            fail(result, message: "Claude Code's settings changed after you reviewed them. Nothing was written. "
                 + "Review the change again.")
        } else {
            fail(result, message: Self.refusal(proposal.action))
        }
        let kept = failure
        await refresh()
        if let kept, failure == nil { failure = kept }
    }

    /// The owner dismissed the sheet: nothing is written.
    public func cancel() {
        proposal = nil
    }

    private static func refusal(_ action: HookChangeProposal.Action) -> String {
        action == .install
            ? "Tether couldn't install its hooks. Claude Code's settings were not changed."
            : "Tether couldn't remove its hooks. Claude Code's settings were not changed."
    }

    private func fail(_ result: HookCommandResult, message: String) {
        let object = Self.object(result.output)
        var details = (object?["message"] as? String) ?? result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if details.isEmpty { details = "The installer exited with status \(result.exitCode)." }
        failure = Failure(message: message, details: details)
    }

    private static func object(_ output: String) -> [String: Any]? {
        guard let line = output.split(whereSeparator: \.isNewline).last,
              let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }
}
