import Foundation
import Synchronization
import SwiftUI
import TetherUI

/// Settings → Agents (E03 story 2; EXPERIENCE.md#mac, #empty-and-error-states): the Claude Code row, whether Tether's
/// hooks are installed, Install / Remove through a diff the owner reviews first, and a plain error with Details.
struct AgentsSettingsView: View {
    let hooks: ClaudeHooksModel

    var body: some View {
        Form {
            Section {
                ClaudeHooksRow(hooks: hooks)
            } footer: {
                if let path = hooks.settingsPath {
                    Text("Settings file: \(path)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .task { await hooks.refresh() }
        .sheet(item: Binding(get: { hooks.proposal }, set: { if $0 == nil { hooks.cancel() } })) { proposal in
            HookDiffSheet(proposal: proposal, confirm: { Task { await hooks.confirm() } }, cancel: { hooks.cancel() })
        }
    }
}

struct ClaudeHooksRow: View {
    let hooks: ClaudeHooksModel
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                symbol
                VStack(alignment: .leading, spacing: 2) {
                    Text(hooks.headline)
                    if let detail = hooks.detail {
                        Text(detail).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if hooks.busy { ProgressView().controlSize(.small) }
                if hooks.canRemove {
                    Button("Remove…") { Task { await hooks.prepare(.uninstall) } }
                }
                if hooks.canInstall {
                    Button("Install…") { Task { await hooks.prepare(.install) } }
                        .buttonStyle(.borderedProminent)
                }
            }
            if let failure = hooks.failure {
                VStack(alignment: .leading, spacing: 4) {
                    Label(failure.message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(SessionStatus.Tone.error.color)
                    DisclosureGroup("Details", isExpanded: $showsDetails) {
                        Text(verbatim: failure.details)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.callout)
                }
            } else if let backup = hooks.lastBackupPath {
                Text("Backup: \(backup)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var symbol: some View {
        switch hooks.state {
        case .on:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(SessionStatus.Tone.running.color)
        case .off, .partial, .outdated:
            Image(systemName: "hand.raised.slash").foregroundStyle(.secondary)
        case .checking:
            Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
        case .unreadable:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(SessionStatus.Tone.error.color)
        }
    }
}

/// The exact change to Claude Code's settings, shown before anything is written (story AC2). Agent-controlled text
/// does not appear here; the diff is the installer's, shown verbatim.
struct HookDiffSheet: View {
    let proposal: HookChangeProposal
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(proposal.title).font(.headline)
            Text(proposal.action == .install
                 ? "Tether adds these lines to \(proposal.settingsPath). A backup is written first; nothing else in the file changes."
                 : "Tether removes these lines from \(proposal.settingsPath). A backup is written first; nothing else in the file changes.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView([.vertical, .horizontal]) {
                Text(DiffText.attributed(proposal.diff))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("Changes to Claude Code's settings")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(proposal.confirmTitle, action: confirm)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 480)
    }
}

/// Added lines green, removed lines red, headers dim (a plain unified diff otherwise).
enum DiffText {
    static func attributed(_ diff: String) -> AttributedString {
        var result = AttributedString()
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            var piece = AttributedString(String(line) + "\n")
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("@@") {
                piece.foregroundColor = .secondary
            } else if line.hasPrefix("+") {
                piece.foregroundColor = SessionStatus.Tone.running.color
            } else if line.hasPrefix("-") {
                piece.foregroundColor = SessionStatus.Tone.error.color
            }
            result += piece
        }
        return result
    }
}

/// Runs the `tetherd` bundled next to the app (`Contents/MacOS/tetherd hooks …`), off the main thread.
struct BundledHookRunner: HookCommandRunning {
    let executable: URL

    static func bundled() -> BundledHookRunner? {
        Bundle.main.url(forAuxiliaryExecutable: "tetherd").map(BundledHookRunner.init)
    }

    func run(_ arguments: [String]) async -> HookCommandResult {
        let executable = executable
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = ["hooks"] + arguments
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                process.standardInput = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: HookCommandResult(exitCode: -1, output: "",
                                                                     errorOutput: error.localizedDescription))
                    return
                }
                // Both pipes drained before the wait, so a large diff never blocks the child.
                let group = DispatchGroup()
                let errData = DataBox()
                group.enter()
                DispatchQueue.global().async {
                    let data = err.fileHandleForReading.readDataToEndOfFile()
                    errData.set(data)
                    group.leave()
                }
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                process.waitUntilExit()
                continuation.resume(returning: HookCommandResult(
                    exitCode: process.terminationStatus, output: String(decoding: outData, as: UTF8.self),
                    errorOutput: String(decoding: errData.get(), as: UTF8.self)))
            }
        }
    }
}

/// The stand-in while XCTest hosts the app, or when `tetherd` is missing: never runs an installer.
struct UnavailableHookRunner: HookCommandRunning {
    var reason: String

    func run(_ arguments: [String]) async -> HookCommandResult {
        HookCommandResult(exitCode: -1, output: "", errorOutput: reason)
    }
}

/// Standard error read on another thread while standard output is read on this one.
private final class DataBox: Sendable {
    private let data = Mutex(Data())
    func set(_ value: Data) { data.withLock { $0 = value } }
    func get() -> Data { data.withLock { $0 } }
}
