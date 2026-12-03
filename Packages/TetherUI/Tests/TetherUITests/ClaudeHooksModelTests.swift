import Foundation
import Synchronization
import Testing
@testable import TetherUI

/// A scripted `tetherd hooks` that records every argument list.
final class FakeHookRunner: HookCommandRunning {
    private let state = Mutex<(calls: [[String]], answers: [String: [HookCommandResult]])>(([], [:]))

    /// Queues `result` for the next call whose first argument is `command` (`status`, `install`, `uninstall`).
    func answer(_ command: String, exit: Int32 = 0, _ json: String, stderr: String = "") {
        state.withLock { $0.answers[command, default: []].append(HookCommandResult(exitCode: exit, output: json + "\n",
                                                                                    errorOutput: stderr)) }
    }

    var calls: [[String]] { state.withLock { $0.calls } }

    func run(_ arguments: [String]) async -> HookCommandResult {
        state.withLock { state in
            state.calls.append(arguments)
            let command = arguments.first ?? ""
            guard var queue = state.answers[command], !queue.isEmpty else {
                return HookCommandResult(exitCode: 64, output: "", errorOutput: "no scripted answer for \(command)")
            }
            let next = queue.removeFirst()
            state.answers[command] = queue
            return next
        }
    }
}

@MainActor @Suite struct ClaudeHooksModelTests {
    static let path = "/tmp/fixture/settings.json"
    static let off = #"{"file_exists":true,"installed":[],"missing":["PermissionRequest"],"settings_path":"/tmp/fixture/settings.json","state":"not_installed"}"#
    static let on = #"{"file_exists":true,"installed":["PermissionRequest"],"missing":[],"settings_path":"/tmp/fixture/settings.json","state":"installed"}"#
    static let dryRun = #"{"action":"install","changed":true,"diff":"--- a\n+++ b\n+  \"hooks\": {}\n","events":["PermissionRequest","Stop"],"original_sha256":"abc123","settings_path":"/tmp/fixture/settings.json","written":false}"#

    private func model(_ runner: FakeHookRunner) -> ClaudeHooksModel {
        ClaudeHooksModel(runner: runner, settingsPath: Self.path, port: 17402)
    }

    // AC1: the row says whether the hooks are installed, in EXPERIENCE.md's words when they are not.
    @Test func statusDrivesTheRow() async {
        let runner = FakeHookRunner()
        runner.answer("status", Self.off)
        runner.answer("status", #"{"installed":["Stop"],"missing":["PermissionRequest","SessionStart"],"settings_path":"/x","state":"partial"}"#)
        runner.answer("status", #"{"installed":[],"missing":["PermissionRequest","Stop"],"outdated":["PermissionRequest","Stop"],"settings_path":"/x","state":"partial"}"#)
        runner.answer("status", Self.on)
        let hooks = model(runner)
        #expect(hooks.state == .checking)
        await hooks.refresh()
        #expect(hooks.state == .off)
        #expect(hooks.headline == "Claude Code: approvals off. Install hook.")
        #expect(hooks.canInstall && !hooks.canRemove)
        #expect(hooks.settingsPath == Self.path)
        await hooks.refresh()
        #expect(hooks.state == .partial(missing: ["PermissionRequest", "SessionStart"]))
        #expect(hooks.detail == "Missing: PermissionRequest, SessionStart.")
        #expect(hooks.canInstall && hooks.canRemove)
        await hooks.refresh()
        #expect(hooks.state == .outdated, "earlier Tether hooks read as an update to install")
        #expect(hooks.headline == "Claude Code: approvals need an update. Install hook.")
        #expect(hooks.canInstall && hooks.canRemove)
        await hooks.refresh()
        #expect(hooks.state == .on)
        #expect(hooks.headline == "Claude Code: approvals on.")
        #expect(!hooks.canInstall && hooks.canRemove)
        #expect(runner.calls.allSatisfy { $0 == ["status", "--json", "--settings-path", Self.path, "--port", "17402"] })
    }

    // AC2: Install shows the exact diff and writes nothing until confirmed; the write names the reviewed bytes.
    @Test func installShowsTheDiffThenWritesTheReviewedFile() async {
        let runner = FakeHookRunner()
        runner.answer("status", Self.off)
        runner.answer("install", Self.dryRun)
        runner.answer("install", #"{"action":"install","backup_path":"/tmp/fixture/settings.json.tether-backup-1","changed":true,"diff":"","events":[],"settings_path":"/tmp/fixture/settings.json","written":true}"#)
        runner.answer("status", Self.on)
        let hooks = model(runner)
        await hooks.refresh()
        await hooks.prepare(.install)
        let proposal = try! #require(hooks.proposal)
        #expect(proposal.diff == "--- a\n+++ b\n+  \"hooks\": {}\n")
        #expect(proposal.originalSHA256 == "abc123")
        #expect(proposal.title == "Install Tether's Claude Code hooks?")
        #expect(runner.calls.last == ["install", "--dry-run", "--json", "--settings-path", Self.path, "--port", "17402"])
        #expect(!runner.calls.contains { $0.contains("--yes") }, "nothing written before the owner confirms")
        await hooks.confirm()
        #expect(runner.calls.contains(["install", "--yes", "--if-sha256", "abc123", "--json", "--settings-path", Self.path,
                                       "--port", "17402"]))
        #expect(hooks.proposal == nil)
        #expect(hooks.state == .on)
        #expect(hooks.failure == nil)
        #expect(hooks.lastBackupPath == "/tmp/fixture/settings.json.tether-backup-1")
    }

    /// A migration install (old loopback-HTTP entries removed, socket entries added) does not claim it only adds lines.
    @Test func theSheetSaysWhenAnInstallReplacesEarlierEntries() {
        func proposal(_ action: HookChangeProposal.Action, _ diff: String) -> HookChangeProposal {
            HookChangeProposal(action: action, settingsPath: "/s.json", diff: diff, events: [], originalSHA256: "0")
        }
        #expect(proposal(.install, "--- a\n+++ b\n+x\n").subtitle.hasPrefix("Tether adds these lines to /s.json."))
        #expect(proposal(.install, "--- a\n+++ b\n-old\n+new\n").subtitle
            .hasPrefix("Tether replaces its earlier hook entries in /s.json with these lines."))
        #expect(proposal(.uninstall, "--- a\n+++ b\n-x\n").subtitle.hasPrefix("Tether removes these lines from /s.json."))
    }

    @Test func cancelWritesNothing() async {
        let runner = FakeHookRunner()
        runner.answer("status", Self.on)
        runner.answer("uninstall", Self.dryRun.replacingOccurrences(of: "\"install\"", with: "\"uninstall\""))
        let hooks = model(runner)
        await hooks.refresh()
        await hooks.prepare(.uninstall)
        #expect(hooks.proposal?.confirmTitle == "Remove")
        hooks.cancel()
        #expect(hooks.proposal == nil)
        await hooks.confirm()
        #expect(!runner.calls.contains { $0.contains("--yes") })
    }

    // A dry run with nothing to change offers no write.
    @Test func aNoOpDryRunOffersNoWrite() async {
        let runner = FakeHookRunner()
        runner.answer("install", #"{"action":"install","changed":false,"diff":"","events":[],"settings_path":"/x","written":false}"#)
        runner.answer("status", Self.on)
        let hooks = model(runner)
        await hooks.prepare(.install)
        #expect(hooks.proposal == nil)
        #expect(hooks.state == .on)
    }

    // AC6: settings that are not JSON: a plain sentence, the installer's message under Details, nothing proposed.
    @Test func malformedSettingsShowAPlainErrorWithDetails() async {
        let runner = FakeHookRunner()
        let refused = #"{"error":"refused","message":"settings.json is not valid JSON: line 3, column 5: expected a value"}"#
        runner.answer("status", exit: 2, refused)
        runner.answer("install", exit: 2, refused)
        let hooks = model(runner)
        await hooks.refresh()
        #expect(hooks.failure?.message == "Tether couldn't read Claude Code's settings.")
        #expect(hooks.state == .unreadable)
        #expect(hooks.headline == "Claude Code: settings can't be read.")
        #expect(hooks.failure?.details == "settings.json is not valid JSON: line 3, column 5: expected a value")
        await hooks.prepare(.install)
        #expect(hooks.proposal == nil)
        #expect(hooks.failure?.message == "Tether couldn't install its hooks. Claude Code's settings were not changed.")
    }

    // The file changed after review: nothing written, the owner is asked to review again.
    @Test func aFileChangedAfterReviewIsNotWritten() async {
        let runner = FakeHookRunner()
        runner.answer("install", Self.dryRun)
        runner.answer("install", exit: 3, #"{"error":"concurrentModification","message":"/tmp/fixture/settings.json changed while it was being edited"}"#)
        runner.answer("status", Self.off)
        let hooks = model(runner)
        await hooks.prepare(.install)
        await hooks.confirm()
        #expect(hooks.failure?.message.hasPrefix("Claude Code's settings changed after you reviewed them.") == true)
        #expect(hooks.state == .off)
    }

    // A runner that is not the installer (no JSON at all): its stderr goes under Details.
    @Test func aBrokenRunnerKeepsItsStderr() async {
        let runner = FakeHookRunner()
        runner.answer("status", exit: 64, "", stderr: "tetherd: unknown argument hooks\n")
        let hooks = model(runner)
        await hooks.refresh()
        #expect(hooks.failure?.details == "tetherd: unknown argument hooks")
    }

    // The upgrade window: earlier loopback hooks are surfaced as an update to review, never written on their own.
    @Test func outdatedHooksAskForAReviewedUpdate() async {
        let runner = FakeHookRunner()
        runner.answer("status", #"{"installed":[],"missing":["PermissionRequest","Stop"],"outdated":["PermissionRequest","Stop"],"settings_path":"/tmp/fixture/settings.json","state":"partial"}"#)
        runner.answer("install", Self.dryRun)
        runner.answer("status", Self.on)
        let hooks = model(runner)
        #expect(!hooks.needsUpdate, "unknown until checked")
        await hooks.refresh()
        #expect(hooks.needsUpdate)
        #expect(ClaudeHooksModel.updateTitle == "Claude Code hooks need an update")
        #expect(ClaudeHooksModel.updateAction == "Review update…")
        await hooks.reviewUpdate()
        #expect(hooks.proposal?.action == .install, "the diff sheet's proposal")
        #expect(runner.calls.last?.contains("--dry-run") == true, "a dry run only: \(runner.calls)")
        #expect(!runner.calls.contains { $0.first == "install" && !$0.contains("--dry-run") })
        await hooks.refresh()
        #expect(!hooks.needsUpdate)
    }
}
