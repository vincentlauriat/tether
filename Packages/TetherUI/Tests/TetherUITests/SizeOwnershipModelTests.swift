import Foundation
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

/// E02 story 2.5 (AD-8) in the terminal model: a non-owner pins the owner's grid and sends no size until it acts;
/// acting sends `Resize` (its fitting size) before the input.
@MainActor @Suite struct SizeOwnershipModelTests {
    let surface = FakeSurface()
    let control = FakeTerminalControl()
    let info = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 120, rows: 40, outSeq: 0, createdAt: 1,
                           name: "zsh", sizeOwner: "local")

    init() {
        control.deviceID = "phone"
        surface.size = (45, 25)
    }

    private func liveModel(_ session: SessionInfo? = nil) -> TerminalSessionModel {
        let model = TerminalSessionModel(session: session ?? info, surface: surface, control: control)
        model.open()
        model.receive(.replay(sessionID: info.sessionID, seq: 0, bytes: Data()))
        return model
    }

    @Test func anotherOwnersGridIsPinnedAndAResumeDoesNotTakeIt() {
        let model = liveModel()
        #expect(!model.isSizeOwner)
        #expect(surface.pinnedGrid.map { [$0.columns, $0.rows] } == [120, 40], "the owner's grid, not reflowed")
        #expect(control.calls == [.attach(info.sessionID)], "going live sends no size while the Mac owns it")
        surface.fit = (50, 20)
        surface.onResize?(50, 20)
        #expect(control.calls == [.attach(info.sessionID)], "the view changing size does not take the size either")
    }

    @Test func typingClaimsTheSizeBeforeTheInput() {
        let model = liveModel()
        surface.fit = (45, 25)
        surface.onInput?(Array("ls\r".utf8))
        #expect(control.calls == [.attach(info.sessionID), .resize(45, 25), .input(Array("ls\r".utf8))])
        #expect(model.isSizeOwner && surface.pinnedGrid == nil, "the grid follows the view at once")
        surface.onInput?(Array("x".utf8))
        #expect(control.calls.last == .input(Array("x".utf8)), "an owner types without resending its size")
    }

    @Test func ownershipMovesWithTheHostsUpdates() {
        let mine = SessionInfo(sessionID: info.sessionID, state: .running, cols: 45, rows: 25, outSeq: 0, createdAt: 1,
                               sizeOwner: "phone")
        let model = liveModel(mine)
        #expect(model.isSizeOwner && surface.pinnedGrid == nil)
        #expect(control.calls.last == .resize(45, 25), "the owner gives its size when it goes live")
        model.receive(.sessionUpdate(SessionUpdate(sessionID: info.sessionID, cols: 100, rows: 30)))
        model.receive(.sessionUpdate(SessionUpdate(sessionID: info.sessionID, sizeOwner: "local")))
        #expect(surface.pinnedGrid.map { [$0.columns, $0.rows] } == [100, 30])
        model.receive(.sessionUpdate(SessionUpdate(sessionID: info.sessionID, cols: 45, rows: 25)))
        model.receive(.sessionUpdate(SessionUpdate(sessionID: info.sessionID, sizeOwner: "phone")))
        #expect(surface.pinnedGrid == nil)
    }

    @Test func focusClaimsTheSize() {
        let model = liveModel()
        surface.fit = (70, 22)
        model.focused()
        #expect(control.calls.last == .resize(70, 22))
        #expect(model.isSizeOwner)
    }

    @Test func anUnknownDeviceNeverPins() {
        control.deviceID = nil
        let model = liveModel()
        #expect(model.isSizeOwner && surface.pinnedGrid == nil)
        #expect(control.calls.last == .resize(45, 25), "single-client behaviour: going live sends the size")
    }
}
