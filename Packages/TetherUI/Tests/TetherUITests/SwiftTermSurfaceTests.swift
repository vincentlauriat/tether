import Foundation
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

@Suite @MainActor struct SwiftTermSurfaceTests {
    @Test func reportsTheRequestedSize() {
        let surface: any TerminalSurface = SwiftTermSurface(columns: 100, rows: 30)
        #expect(surface.size.columns == 100)
        #expect(surface.size.rows == 30)
    }

    @Test func acceptsBytesAndResets() {
        let surface = SwiftTermSurface()
        surface.feed(Array("hello".utf8))
        #expect(surface.text().contains("hello"))
        surface.reset()
        #expect(surface.size.columns == 80)
    }

    @Test func fontSizeIsClamped() {
        let surface = SwiftTermSurface()
        surface.fontSize = 40
        #expect(surface.fontSize == 28)
        surface.fontSize = 2
        #expect(surface.fontSize == 9)
    }

    #if os(macOS)
    /// Reopening a window replays the session from offset 0; a device-attributes query in that history must not
    /// be answered into the live session. The same query arriving live is answered.
    @Test func queriesInHistoryAreNotAnsweredButLiveOnesAre() async throws {
        let surface = SwiftTermSurface()
        var sent: [[UInt8]] = []
        surface.onInput = { sent.append($0) }
        surface.feedHistory(Array("\u{1b}[c".utf8))
        try await Task.sleep(for: .milliseconds(200))
        #expect(sent.isEmpty)

        surface.feed(Array("\u{1b}[c".utf8))
        try await Task.sleep(for: .milliseconds(200))
        #expect(!sent.isEmpty, "a live DA1 query is answered")
    }

    /// 2.2 deferred: a keystroke in the same main-queue turn as a replay chunk was dropped as a replayed answer.
    @Test func aKeyTypedWhileAReplayDrawsIsSentAndTheReplayedQueryIsNot() async throws {
        let surface = SwiftTermSurface()
        var sent: [[UInt8]] = []
        surface.onInput = { sent.append($0) }
        surface.feedHistory(Array("\u{1b}[c".utf8))
        surface.send(key: .text("x"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(sent == [Array("x".utf8)])
    }

    /// The gap marker survives the snapshot's screen clear: it sits in the scrollback just above the repaint.
    @Test func theGapMarkerStaysAboveTheRepaint() {
        let surface = SwiftTermSurface(columns: 40, rows: 6)
        let control = NullControl()
        let info = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 40, rows: 6, outSeq: 0, createdAt: 1)
        let model = TerminalSessionModel(session: info, surface: surface, control: control,
                                         timing: .init(grace: .zero))
        model.open()
        model.willAttach(from: nil)
        model.receive(.replay(sessionID: info.sessionID, seq: 0, bytes: Data("old line\r\n".utf8)))
        model.connectionLost()
        model.resuming()
        model.receive(.snapshotBegin(SnapshotBegin(sessionID: info.sessionID, snapSeq: 900, cols: 40, rows: 6,
                                                   lineFeeds: 31)))
        model.receive(.snapshotChunk(sessionID: info.sessionID,
                                     bytes: Data("\u{1b}[?1049l\u{1b}[r\u{1b}[H\u{1b}[2Jnew screen".utf8)))
        let text = surface.text()
        #expect(text.contains("old line"))
        #expect(text.contains("── 30 lines not available ──"))
        #expect(text.contains("new screen"))
        let markerAt = try? #require(text.range(of: "not available")).lowerBound
        let screenAt = try? #require(text.range(of: "new screen")).lowerBound
        if let markerAt, let screenAt { #expect(markerAt < screenAt) }
    }

    @Test func clearLocalViewSendsNothing() async throws {
        let surface = SwiftTermSurface()
        var sent: [[UInt8]] = []
        surface.onInput = { sent.append($0) }
        surface.feed(Array("old output\r\n".utf8))
        surface.clearLocalView()
        try await Task.sleep(for: .milliseconds(100))
        #expect(sent.isEmpty)
        #expect(!surface.text().contains("old output"))
    }
    #endif
}

@MainActor final class NullControl: TerminalSessionControl {
    func attach(_ terminal: TerminalSessionModel) {}
    func detach(_ terminal: TerminalSessionModel) {}
    func sendInput(_ bytes: [UInt8], to sessionID: WireID) {}
    func resize(_ sessionID: WireID, columns: Int, rows: Int) {}
}
