import Foundation
import Testing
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
