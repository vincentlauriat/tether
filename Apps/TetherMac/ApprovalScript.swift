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
        guard let controller, let inbox = controller.inbox else { return }
        let words = command.split(separator: " ").map(String.init)
        guard let verb = words.first else { return }
        let target = words.count > 1 ? WireID(string: words[1]).flatMap(inbox.card) : inbox.pending.first
        switch verb {
        case "approve": await target?.tap(.approve)
        case "deny": await target?.tap(.deny)
        case "select": if let id = target?.id { controller.openApproval(id) }
        default: break
        }
    }

    private func writeState() {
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
}
#endif
