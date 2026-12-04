import Foundation
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

/// Story 2.7: a fold resizes the view several times; with a settle interval the owner sends one `Resize`, with the
/// final size, after the last change. AD-8 is unchanged.
@MainActor @Suite struct ResizeSettleTests {
    let surface = FakeSurface()
    let control = FakeTerminalControl()
    let settle = Duration.milliseconds(80)

    init() {
        control.deviceID = "phone"
        surface.size = (45, 25)
    }

    private func liveModel(owner: String) -> TerminalSessionModel {
        let info = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 45, rows: 25, outSeq: 0,
                               createdAt: 1, sizeOwner: owner)
        let model = TerminalSessionModel(session: info, surface: surface, control: control)
        model.resizeSettle = settle
        model.open()
        model.receive(.replay(sessionID: info.sessionID, seq: 0, bytes: Data()))
        return model
    }

    private func resizes() -> [FakeTerminalControl.Call] {
        control.calls.filter { if case .resize = $0 { true } else { false } }
    }

    private func burst() async throws {
        for size in [(60, 30), (70, 28), (88, 26)] {
            surface.fit = size
            surface.onResize?(size.0, size.1)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func aBurstOfResizesSendsOneResizeWithTheFinalSize() async throws {
        let model = liveModel(owner: "phone")
        let before = resizes().count
        try await burst()
        #expect(resizes().count == before, "nothing while the view keeps changing")
        try await Task.sleep(for: .milliseconds(250))
        #expect(resizes().dropFirst(before) == [.resize(88, 26)])
        _ = model
    }

    /// The keyboard hides during a display swap and comes back after the settle: the hold keeps the PTY at its
    /// size instead of sending the keyboard-less grid and then the old one again.
    @Test func aHeldResizeWaitsForTheHoldNotTheSettle() async throws {
        let model = liveModel(owner: "phone")
        let before = resizes().count
        model.holdResize(for: .milliseconds(400))
        surface.fit = (45, 40)
        surface.onResize?(45, 40)
        try await Task.sleep(for: .milliseconds(200))
        #expect(resizes().count == before, "still held after the settle")
        surface.fit = (45, 25)
        surface.onResize?(45, 25)
        model.releaseResizeHold()
        try await Task.sleep(for: .milliseconds(250))
        #expect(resizes().count == before, "back to the size the host already has: nothing sent")
        _ = model
    }

    @Test func aHoldThatRunsOutSendsTheFinalSize() async throws {
        let model = liveModel(owner: "phone")
        let before = resizes().count
        model.holdResize(for: .milliseconds(200))
        surface.fit = (45, 40)
        surface.onResize?(45, 40)
        try await Task.sleep(for: .milliseconds(120))
        #expect(resizes().count == before)
        try await Task.sleep(for: .milliseconds(250))
        #expect(resizes().dropFirst(before) == [.resize(45, 40)])
        _ = model
    }

    @Test func aNonOwnerSendsNothing() async throws {
        let model = liveModel(owner: "local")
        let before = resizes().count
        try await burst()
        try await Task.sleep(for: .milliseconds(250))
        #expect(resizes().count == before, "AD-8: only the owner sends its size")
        _ = model
    }

    @Test func typingDuringTheSettleClaimsAtOnceWithoutADuplicate() async throws {
        let model = liveModel(owner: "phone")
        let before = control.calls.count
        surface.fit = (70, 28)
        surface.onResize?(70, 28)
        surface.onInput?(Array("x".utf8))
        #expect(Array(control.calls.dropFirst(before)) == [.resize(70, 28), .input(Array("x".utf8))])
        try await Task.sleep(for: .milliseconds(250))
        #expect(Array(control.calls.dropFirst(before)).count == 2, "the cancelled settle sends nothing more")
        _ = model
    }

    @Test func withoutASettleEachResizeGoesAtOnce() {
        let info = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 45, rows: 25, outSeq: 0,
                               createdAt: 1, sizeOwner: "phone")
        let model = TerminalSessionModel(session: info, surface: surface, control: control)
        model.open()
        model.receive(.replay(sessionID: info.sessionID, seq: 0, bytes: Data()))
        surface.fit = (60, 30)
        surface.onResize?(60, 30)
        #expect(control.calls.last == .resize(60, 30), "the Mac keeps its immediate resize")
    }
}
