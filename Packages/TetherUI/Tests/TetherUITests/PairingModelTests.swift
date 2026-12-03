import Foundation
import Testing
@testable import TetherUI

/// A host stand-in that records every call.
actor FakePairingControl: PairingControl {
    private(set) var issued = 0
    private(set) var cancelled = 0
    private(set) var revoked: [String] = []
    var rows: [PairedDeviceRow]
    var failIssue = false
    let base: Date

    init(base: Date, rows: [PairedDeviceRow] = []) {
        self.base = base
        self.rows = rows
    }

    func setFailIssue(_ fail: Bool) { failIssue = fail }

    func issuePairingCode() async throws -> PairingCode {
        struct Refused: Error {}
        if failIssue { throw Refused() }
        issued += 1
        return PairingCode(uri: "tether://pair?v=1&n=\(issued)", expiresAt: base.addingTimeInterval(Double(300 * issued)))
    }

    func cancelPairingCode() async throws { cancelled += 1 }

    func pairedDevices() async throws -> [PairedDeviceRow] { rows }

    func revokeDevice(_ id: String) async throws {
        revoked.append(id)
        rows.removeAll { $0.id == id }
    }
}

@MainActor final class ManualClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@Suite @MainActor struct PairingModelTests {
    let base = Date(timeIntervalSince1970: 1_764_547_200)

    @Test func showsTheCodeCountsDownAndReissuesOnExpiry() async {
        let control = FakePairingControl(base: base)
        let clock = ManualClock(base)
        let panel = PairingPanelModel(control: control, tickInterval: .seconds(3600), now: { clock.now })
        await panel.open()
        #expect(panel.phase == .showing(PairingCode(uri: "tether://pair?v=1&n=1", expiresAt: base.addingTimeInterval(300))))
        #expect(panel.countdown == "5:00")

        clock.now = base.addingTimeInterval(61.2)
        await panel.tick()
        #expect(panel.countdown == "3:59")

        clock.now = base.addingTimeInterval(300)
        await panel.tick()
        #expect(await control.issued == 2, "a new code replaces the expired one")
        guard case .showing(let code) = panel.phase else {
            Issue.record("no code after expiry")
            return
        }
        #expect(code.uri.hasSuffix("n=2"))
        #expect(panel.countdown == "5:00")
        await panel.cancel()
    }

    @Test func cancelInvalidatesTheCodeAtOnce() async {
        let control = FakePairingControl(base: base)
        let panel = PairingPanelModel(control: control, tickInterval: .seconds(3600), now: { Date(timeIntervalSince1970: 1_764_547_200) })
        await panel.open()
        await panel.cancel()
        #expect(panel.phase == .idle)
        #expect(panel.secondsLeft == 0)
        #expect(await control.cancelled == 1)
        await panel.tick()
        #expect(await control.issued == 1, "a closed panel issues nothing")
    }

    /// UXQ-3: Copy Pairing Link puts the QR's URI on the pasteboard; the link leaves with its code.
    @Test func aCopiedLinkIsClearedWhenItsCodeIsGone() async {
        let control = FakePairingControl(base: base)
        let clock = ManualClock(base)
        let clipboard = FakeClipboard()
        let panel = PairingPanelModel(control: control, clipboard: clipboard, tickInterval: .seconds(3600),
                                      now: { clock.now })
        #expect(!panel.canCopyLink)
        await panel.open()
        #expect(panel.canCopyLink)
        panel.copyLink()
        #expect(clipboard.contents == "tether://pair?v=1&n=1")
        #expect(panel.linkCopied)

        clock.now = base.addingTimeInterval(300)
        await panel.tick()
        #expect(clipboard.contents == nil, "the expired code's link is cleared on re-issue")
        #expect(!panel.linkCopied)

        panel.copyLink()
        #expect(clipboard.contents == "tether://pair?v=1&n=2")
        await panel.cancel()
        #expect(clipboard.contents == nil, "closing the panel clears the link")
    }

    @Test func aLinkIsNotClearedOverSomethingCopiedSince() async {
        let control = FakePairingControl(base: base)
        let clipboard = FakeClipboard()
        let panel = PairingPanelModel(control: control, clipboard: clipboard, tickInterval: .seconds(3600))
        await panel.open()
        panel.copyLink()
        clipboard.ownerCopies("notes")
        await panel.cancel()
        #expect(clipboard.contents == "notes")
    }

    /// Quitting does not close windows, so the panel's cancel never runs: the link is cleared on terminate.
    @Test func quittingClearsTheCopiedLink() async {
        let clipboard = FakeClipboard()
        let panel = PairingPanelModel(control: FakePairingControl(base: base), clipboard: clipboard,
                                      tickInterval: .seconds(3600))
        panel.copyLink()
        #expect(clipboard.contents == nil, "nothing to copy before a code is shown")
        await panel.open()
        panel.copyLink()
        panel.copyLink()
        panel.appWillTerminate()
        #expect(clipboard.contents == nil)
        await panel.cancel()
    }

    @Test func noClipboardMeansNoCopyButton() async {
        let panel = PairingPanelModel(control: FakePairingControl(base: base), tickInterval: .seconds(3600))
        await panel.open()
        #expect(!panel.canCopyLink)
        await panel.cancel()
    }

    @Test func aRefusedIssueShowsAFailure() async {
        let control = FakePairingControl(base: base)
        await control.setFailIssue(true)
        let panel = PairingPanelModel(control: control, tickInterval: .seconds(3600))
        await panel.open()
        guard case .failed = panel.phase else {
            Issue.record("expected a failure, got \(panel.phase)")
            return
        }
        await panel.cancel()
    }

    @Test func removeRevokesAndReloads() async {
        let rows = [PairedDeviceRow(id: "aaa", name: "iPhone", pairedAt: base),
                    PairedDeviceRow(id: "bbb", name: "iPad", pairedAt: base)]
        let control = FakePairingControl(base: base, rows: rows)
        let list = DevicesListModel(control: control)
        await list.reload()
        #expect(list.devices == rows)
        await list.remove("aaa")
        #expect(await control.revoked == ["aaa"])
        #expect(list.devices.map(\.id) == ["bbb"])
        #expect(list.errorMessage == nil)
    }
}

/// A pasteboard stand-in: a change count bumped on every write, like `NSPasteboard`.
@MainActor
private final class FakeClipboard: PairingLinkClipboard {
    private(set) var contents: String?
    private var changeCount = 0

    func write(_ link: String) -> Int {
        changeCount += 1
        contents = link
        return changeCount
    }

    func clear(ifUnchangedSince token: Int) {
        guard token == changeCount else { return }
        changeCount += 1
        contents = nil
    }

    func ownerCopies(_ text: String) {
        changeCount += 1
        contents = text
    }
}
