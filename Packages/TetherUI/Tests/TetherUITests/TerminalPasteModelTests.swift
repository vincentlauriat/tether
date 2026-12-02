import Foundation
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

/// Story 2.4 at the model: the paste policy, the "↓ New output" pill and the VoiceOver readouts.
@MainActor @Suite struct TerminalPasteModelTests {
    let surface = FakeSurface()
    let control = FakeTerminalControl()
    let info = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0, createdAt: 1,
                           name: "build", cwd: "/Users/me/project")

    private func liveModel() -> TerminalSessionModel {
        let model = TerminalSessionModel(session: info, surface: surface, control: control,
                                         timing: .init(grace: .zero))
        model.open()
        model.receive(.replay(sessionID: info.sessionID, seq: 0, bytes: Data("$ ".utf8)))
        control.calls.removeAll()
        return model
    }

    private var inputs: [[UInt8]] {
        control.calls.compactMap { if case .input(let bytes) = $0 { bytes } else { nil } }
    }

    @Test func aShortPasteIsSentAtOnceThroughTheInputPath() {
        let model = liveModel()
        surface.onPasteRequest?("make test\n")
        #expect(model.pendingPaste == nil)
        #expect(surface.pasted == ["make test\n"])
        #expect(inputs == [Array("make test\r".utf8)])
    }

    @Test func moreThanFiveLinesWaitForConfirmation() {
        let model = liveModel()
        let text = (1...6).map { "echo \($0)" }.joined(separator: "\n")
        surface.onPasteRequest?(text)
        #expect(model.pendingPaste?.lineCount == 6)
        #expect(inputs.isEmpty, "nothing reaches the host before the owner confirms")

        model.confirmPaste()
        #expect(model.pendingPaste == nil)
        #expect(inputs == [Array(PasteText(text).normalized.utf8)])
        model.confirmPaste()
        #expect(inputs.count == 1, "a confirmation sends once")
    }

    @Test func cancellingAPasteSendsNothing() {
        let model = liveModel()
        surface.onPasteRequest?((1...9).map(String.init).joined(separator: "\n"))
        model.cancelPaste()
        model.confirmPaste()
        #expect(model.pendingPaste == nil)
        #expect(inputs.isEmpty)
    }

    @Test func aPasteWhileReconnectingRidesTheCappedQueue() {
        let model = liveModel()
        var refused = 0
        model.onInputRefused = { refused += 1 }
        model.connectionLost()
        surface.onPasteRequest?("git status")
        #expect(model.queuedKeys == 1)
        surface.onPasteRequest?(String(repeating: "x", count: 300))
        #expect(refused == 1, "over the 256-byte queue the paste is refused, never cut")
        #expect(inputs.isEmpty)
    }

    @Test func noPasteIntoAnExitedSession() {
        let model = liveModel()
        model.refresh(SessionInfo(sessionID: info.sessionID, state: .exited, cols: 80, rows: 24, outSeq: 2,
                                  createdAt: 1, exitCode: 0))
        surface.onPasteRequest?((1...9).map(String.init).joined(separator: "\n"))
        #expect(model.pendingPaste == nil)
        #expect(surface.pasted.isEmpty)
    }

    @Test func outputWhileScrolledAwayShowsThePillUntilBackAtTheBottom() {
        let model = liveModel()
        model.receive(.output(sessionID: info.sessionID, seq: 2, bytes: Data("a\r\n".utf8)))
        #expect(!model.newOutputBelow)

        surface.isScrolledAway = true
        surface.onScrolledAwayChange?(true)
        model.receive(.output(sessionID: info.sessionID, seq: 5, bytes: Data("b\r\n".utf8)))
        #expect(model.newOutputBelow)
        model.jumpToLive()
        #expect(!model.newOutputBelow)
        #expect(surface.scrolledToLive == 1)

        surface.isScrolledAway = true
        model.receive(.output(sessionID: info.sessionID, seq: 8, bytes: Data("c\r\n".utf8)))
        #expect(model.newOutputBelow)
        surface.isScrolledAway = false
        surface.onScrolledAwayChange?(false)
        #expect(!model.newOutputBelow, "scrolling back down by hand hides the pill")
    }

    @Test func voiceOverReadsTheSummaryAndOnlyTheOutputSinceTheLastInput() {
        let model = liveModel()
        #expect(model.accessibilitySummary == "build, running")
        model.receive(.output(sessionID: info.sessionID, seq: 2, bytes: Data("old\r\n".utf8)))
        surface.screen = "$ make test\n"
        surface.onInput?(Array("make test\r".utf8))
        #expect(model.lastCommand == "make test")
        #expect(model.accessibilitySummary == "build, running, last command make test")
        #expect(model.newOutputReadout == "No new output.")
        model.receive(.output(sessionID: info.sessionID, seq: 7, bytes: Data("\u{1b}[32mPASS\u{1b}[0m\r\n$ ".utf8)))
        #expect(model.newOutputReadout == "PASS\n$")

        // Typed without echo (a password prompt): never read out.
        surface.screen = "Password:\n"
        surface.onInput?(Array("hunter2\r".utf8))
        #expect(model.lastCommand == "make test")
    }

    @Test func readScreenReadsTheVisibleRows() {
        let model = liveModel()
        surface.size = (80, 2)
        surface.screen = "scrolled off\nline one\nline two\n\n"
        #expect(model.screenReadout == "line one\nline two")
        #expect(model.screenLines() == ["scrolled off", "line one", "line two"])
    }
}
