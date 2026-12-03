#if DEBUG
import AppKit
import Foundation
import TetherCore
import TetherUI

/// The approval driver of `Scripts/e2e-mac-approvals.sh` (DEBUG builds only, `-TetherScriptDir DIR`).
///
/// - It writes `DIR/approvals.txt` whenever the inbox changes: what the cards and the Inbox show, as text the e2e
///   asserts (`badge`, `glyph`, one `pending`/`card` line per card with its status line and whether its buttons
///   show, one `history` line per history row).
/// - It runs each command written to `DIR/command` (then deletes the file): `approve [request_id]` or
///   `deny [request_id]` answer a card through `ApprovalCardModel.tap`, the call the card's buttons and ⌘⏎/⌘⌫ make
///   (oldest pending card when no id is given); `select request_id` opens the cockpit on that approval.
/// - Settings (E03 stories 2 and 4): `settings devices|notifications|agents` opens that Settings tab;
///   `hooks refresh|install|uninstall|confirm|cancel` call what the Agents row's buttons and its diff sheet call
///   (`install`/`uninstall` only prepare the reviewed diff; `confirm` writes it); the row is dumped to `hooks.txt`;
///   `snapshot NAME` writes `NAME.png` (and `NAME-sheet.png`) of the front window, and `NAME-alert.png` of a modal
///   alert, drawn by the app; `alert review|later` answers the launch alert about outdated hooks (`update` in
///   `hooks.txt` says whether the menu bar panel shows its row);
///   `push refresh|import TEAM KEY PATH` drive the iPhone push row, dumped to `push.txt`.
@MainActor
final class ApprovalScript {
    private weak var controller: AppController?
    private let folder: URL
    private var lastState = ""

    init(controller: AppController, directory: String) {
        self.controller = controller
        folder = URL(fileURLWithPath: directory, isDirectory: true)
    }

    func start() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func tick() async {
        let commandURL = folder.appending(path: "command")
        if let text = try? String(contentsOf: commandURL, encoding: .utf8) {
            try? FileManager.default.removeItem(at: commandURL)
            await run(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        writeState()
    }

    private func run(_ command: String) async {
        guard let controller else { return }
        let words = command.split(separator: " ").map(String.init)
        guard let verb = words.first else { return }
        let argument = words.count > 1 ? words[1] : ""
        switch verb {
        case "settings":
            controller.openSettings(SettingsTab(rawValue: argument) ?? .devices)
            return
        case "push":
            // `push refresh` / `push import TEAM KEY PATH`: what the iPhone push row's fields and Import do.
            guard let model = controller.pushKey else { return }
            if argument == "import", words.count == 5 {
                model.teamID = words[2]
                model.keyID = words[3]
                model.keyFile = URL(fileURLWithPath: words[4])
                await model.importKey()
            } else {
                await model.refresh()
            }
            return
        case "alert":
            // The launch alert runs a modal loop; this ends it with the button's answer.
            guard NSApp.modalWindow != nil else { return }
            NSApp.stopModal(withCode: argument == "review" ? .alertFirstButtonReturn : .alertSecondButtonReturn)
            return
        case "snapshot":
            DevSnapshots.write(named: argument, to: folder.path(percentEncoded: false))
            return
        case "hooks":
            switch argument {
            case "refresh": await controller.hooks.refresh()
            case "install": await controller.hooks.prepare(.install)
            case "uninstall": await controller.hooks.prepare(.uninstall)
            case "confirm": await controller.hooks.confirm()
            case "cancel": controller.hooks.cancel()
            default: break
            }
            return
        default: break
        }
        guard let inbox = controller.inbox else { return }
        let target = words.count > 1 ? WireID(string: words[1]).flatMap(inbox.card) : inbox.pending.first
        switch verb {
        case "approve": await target?.tap(.approve)
        case "deny": await target?.tap(.deny)
        case "select": if let id = target?.id { controller.openApproval(id) }
        default: break
        }
    }

    private func writeState() {
        writeHooksState()
        guard let controller, let inbox = controller.inbox else { return }
        let time: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }
        var lines = ["badge\t\(inbox.pendingCount)", "glyph\t\(controller.model.glyph)",
                     "connected\t\(inbox.connected)"]
        for card in inbox.cards {
            let kind = card.card.isOpen ? "pending" : "card"
            lines.append("\(kind)\t\(card.id.string)\t\(card.card.request.tool)\t\(card.statusText(time: time) ?? "")"
                         + "\tbuttons=\(card.card.buttons.visible)")
        }
        for record in inbox.history(now: Date()) {
            lines.append("history\t\(record.requestID.string)\t\(record.tool ?? "")\t\(record.statusText(time: time))")
        }
        let state = lines.joined(separator: "\n") + "\n"
        guard state != lastState else { return }
        lastState = state
        try? Data(state.utf8).write(to: folder.appending(path: "approvals.txt"), options: [.atomic])
    }

    private var lastHooksState = ""

    /// Settings → Agents as the row shows it: `headline`, `detail`, `busy`, `install`/`remove` (button shown),
    /// `failure`/`details`, `proposal` (action, sha, diff lines), `backup`, `settings`.
    private var lastPushState = ""

    /// Settings → Notifications, iPhone push: `headline`, `detail`, `error` (`push.txt`).
    private func writePushState() {
        guard let model = controller?.pushKey else { return }
        let state = ["headline\t\(model.headline)", "detail\t\(model.detail)", "error\t\(model.errorMessage ?? "")",
                     "busy\t\(model.busy)"].joined(separator: "\n") + "\n"
        guard state != lastPushState else { return }
        lastPushState = state
        try? Data(state.utf8).write(to: folder.appending(path: "push.txt"), options: [.atomic])
    }

    private func writeHooksState() {
        writePushState()
        guard let hooks = controller?.hooks else { return }
        var lines = ["headline\t\(hooks.headline)", "detail\t\(hooks.detail ?? "")", "busy\t\(hooks.busy)",
                     "install\t\(hooks.canInstall)", "remove\t\(hooks.canRemove)",
                     "settings\t\(hooks.settingsPath ?? "")", "backup\t\(hooks.lastBackupPath ?? "")",
                     "update\t\(hooks.needsUpdate)", "alert\t\(NSApp.modalWindow != nil)"]
        if let failure = hooks.failure {
            lines.append("failure\t\(failure.message)")
            lines.append("details\t\(failure.details.replacingOccurrences(of: "\n", with: " "))")
        }
        if let proposal = hooks.proposal {
            let diff = proposal.diff.split(separator: "\n")
            lines.append("proposal\t\(proposal.action.rawValue)\t\(proposal.originalSHA256)\t"
                         + "added=\(diff.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }.count)\t"
                         + "removed=\(diff.filter { $0.hasPrefix("-") && !$0.hasPrefix("---") }.count)")
        }
        let state = lines.joined(separator: "\n") + "\n"
        guard state != lastHooksState else { return }
        lastHooksState = state
        try? Data(state.utf8).write(to: folder.appending(path: "hooks.txt"), options: [.atomic])
    }
}
#endif
