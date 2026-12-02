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

    /// Story 2.5 (AD-8): a pinned grid keeps the owner's cols×rows whatever the view's size (letter-boxed when the
    /// view is larger, scaled down when smaller); the view's own fitting size is reported, the pinned grid is not.
    @Test func aPinnedGridKeepsItsSizeAndReportsTheViewsFit() {
        let surface = SwiftTermSurface(columns: 80, rows: 24)
        var reported: [[Int]] = []
        surface.onResize = { reported.append([$0, $1]) }
        surface.hostView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let owned = surface.size
        #expect(owned.columns > 40 && owned.rows > 10, "unpinned, the grid fills the view")
        #expect(reported.last == [owned.columns, owned.rows])

        reported = []
        surface.pinnedGrid = (40, 10)
        #expect(surface.size == (40, 10), "the owner's grid, not this view's")
        #expect(surface.fittingSize == owned, "the view still holds its own grid")
        #expect(reported.isEmpty, "pinning is not this view resizing")
        #expect(surface.view.frame.width < 600 && surface.view.frame.minX > 0, "letter-boxed in the middle")

        surface.hostView.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        #expect(surface.size == (40, 10), "scaled down, never reflowed")
        #expect(surface.hostView.bounds.width > 200, "drawn smaller through the container's bounds")
        #expect(reported.count == 1 && reported[0] != [40, 10], "the smaller view's fit is reported")

        surface.pinnedGrid = nil
        surface.hostView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        #expect(surface.size == owned, "unpinned, the grid follows the view again")
    }

    /// A pinned (non-owner) terminal does not answer live queries: the owner's terminal does.
    @Test func aPinnedSurfaceAnswersNoQueries() async throws {
        let surface = SwiftTermSurface()
        var sent: [[UInt8]] = []
        surface.onInput = { sent.append($0) }
        surface.pinnedGrid = (40, 10)
        surface.feed(Array("\u{1b}[c".utf8))
        surface.send(key: .text("x"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(sent == [Array("x".utf8)], "typing still goes out")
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

    /// Story 2.4: an OSC 52 write in live output reaches the clipboard hook; the same write inside replayed history
    /// does not (no stale clipboard on reopen); an OSC 52 read is never answered.
    @Test func osc52WritesAreDeliveredLiveOnlyAndReadsAreNeverAnswered() async throws {
        let surface = SwiftTermSurface()
        var copied: [String] = []
        var sent: [[UInt8]] = []
        surface.onClipboardCopy = { copied.append($0) }
        surface.onInput = { sent.append($0) }
        let write = Array("\u{1b}]52;c;\(Data("from the host".utf8).base64EncodedString())\u{07}".utf8)

        surface.feedHistory(write)
        surface.feed(Array("\u{1b}]52;c;?\u{07}".utf8))
        try await Task.sleep(for: .milliseconds(200))
        #expect(copied.isEmpty, "a write in replayed history is dropped")
        #expect(sent.isEmpty, "the device clipboard is never sent to the host")

        surface.feedHistory(Array("old".utf8))
        surface.feed(write)
        try await Task.sleep(for: .milliseconds(200))
        #expect(copied == ["from the host"], "a live write right after a replay still lands")
    }

    /// Story 2.4: a paste is wrapped in bracketed paste only once the program enabled mode 2004; line breaks become
    /// CR and ESC inside the text is blanked, so the text cannot close the bracket early.
    @Test func pastesAreBracketedOnlyWhenTheProgramAskedForIt() async throws {
        let surface = SwiftTermSurface()
        var sent: [UInt8] = []
        surface.onInput = { sent += $0 }
        surface.paste(text: "a\nb")
        try await Task.sleep(for: .milliseconds(200))
        #expect(sent == Array("a\rb".utf8))

        sent = []
        surface.feed(Array("\u{1b}[?2004h".utf8))
        surface.paste(text: "a\r\nb\u{1b}[201~c")
        try await Task.sleep(for: .milliseconds(200))
        #expect(sent == Array("\u{1b}[200~a\rb [201~c\u{1b}[201~".utf8))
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
