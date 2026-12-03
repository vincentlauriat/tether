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

    /// A device completed `PairComplete` with the live code.
    func pair(_ row: PairedDeviceRow) { rows.append(row) }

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

    /// The panel learns a code was used: it says who paired, stops counting down and clears the copied link.
    @Test func aNewDeviceEndsThePanelWithWhoPaired() async {
        let old = PairedDeviceRow(id: "old", name: "iPad", pairedAt: base)
        let control = FakePairingControl(base: base, rows: [old])
        let clipboard = FakeClipboard()
        let clock = ManualClock(base)
        let panel = PairingPanelModel(control: control, clipboard: clipboard, tickInterval: .seconds(3600),
                                      now: { clock.now })
        var reported: [PairedDeviceRow] = []
        panel.onPaired = { reported.append($0) }
        await panel.open()
        panel.copyLink()
        await panel.tick()
        guard case .showing = panel.phase else {
            Issue.record("an already-paired device must not end the panel")
            return
        }
        let phone = PairedDeviceRow(id: "new", name: "Vincent's iPhone", pairedAt: base)
        await control.pair(phone)
        await panel.tick()
        #expect(panel.phase == .paired(phone))
        #expect(reported == [phone])
        #expect(clipboard.contents == nil, "the used code's link is cleared")
        #expect(!panel.canCopyLink)
        #expect(PairingPanelModel.pairedText(phone) == "Paired with Vincent's iPhone.")
        clock.now = base.addingTimeInterval(600)
        await panel.tick()
        #expect(await control.issued == 1, "no new code after a pairing")
        await panel.cancel()
    }

    /// Review HIGH: Esc while the host answers the first `host.device_list` leaves no live code and no ticker.
    @Test func cancellingDuringTheSnapshotIssuesNothing() async {
        let control = GatedPairingControl()
        let panel = PairingPanelModel(control: control, tickInterval: .milliseconds(10))
        let opening = Task { await panel.open() }
        await control.waitUntilAsked()
        await panel.cancel()
        await control.release()
        await opening.value
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await control.issued == 0)
        #expect(panel.phase == .idle)
    }

    /// A device that pairs again keeps its id; its new `paired_at` still counts as a pairing. A revocation does not.
    @Test func aRepairCountsAndARevocationDoesNot() async {
        let phone = PairedDeviceRow(id: "p", name: "iPhone", pairedAt: base)
        let ipad = PairedDeviceRow(id: "i", name: "iPad", pairedAt: base)
        let control = FakePairingControl(base: base, rows: [phone, ipad])
        let panel = PairingPanelModel(control: control, tickInterval: .seconds(3600))
        await panel.open()
        try? await control.revokeDevice("i")
        await panel.tick()
        guard case .showing = panel.phase else {
            Issue.record("a revocation is not a pairing")
            return
        }
        try? await control.revokeDevice("p")
        let again = PairedDeviceRow(id: "p", name: "iPhone", pairedAt: base.addingTimeInterval(60))
        await control.pair(again)
        await panel.tick()
        #expect(panel.phase == .paired(again))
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

/// Holds the first `pairedDevices()` until released, to cancel the panel mid-open.
private actor GatedPairingControl: PairingControl {
    private(set) var issued = 0
    private var asked: CheckedContinuation<Void, Never>?
    private var gate: CheckedContinuation<Void, Never>?
    private var wasAsked = false

    func waitUntilAsked() async {
        if wasAsked { return }
        await withCheckedContinuation { asked = $0 }
    }

    func release() { gate?.resume(); gate = nil }

    func pairedDevices() async throws -> [PairedDeviceRow] {
        if !wasAsked {
            wasAsked = true
            asked?.resume()
            asked = nil
            await withCheckedContinuation { gate = $0 }
        }
        return []
    }

    func issuePairingCode() async throws -> PairingCode {
        issued += 1
        return PairingCode(uri: "tether://pair?v=1", expiresAt: Date().addingTimeInterval(300))
    }

    func cancelPairingCode() async throws {}
    func revokeDevice(_ id: String) async throws {}
}
