import Foundation
#if os(macOS)
import AppKit
#endif
import Testing
import TetherClient
import TetherCore
@testable import TetherUI

@MainActor final class FakeSurface: TerminalSurface {
    var size: (columns: Int, rows: Int) = (80, 24)
    /// What the view would hold; the real surface reports it while a grid is pinned.
    var fit: (columns: Int, rows: Int)?
    var fittingSize: (columns: Int, rows: Int) { fit ?? size }
    var pinnedGrid: (columns: Int, rows: Int)?
    var live: [[UInt8]] = []
    var history: [[UInt8]] = []
    var resets = 0
    var clears = 0
    var onInput: (@MainActor ([UInt8]) -> Void)?
    var onResize: (@MainActor (Int, Int) -> Void)?
    var onClipboardCopy: (@MainActor (String) -> Void)?
    var theme: TerminalTheme = .day
    var fontSize: Double = 13
    var optionAsMeta = true
    #if os(macOS)
    let view = NSView()
    var hostView: NSView { view }
    #endif

    func feed(_ bytes: [UInt8]) { live.append(bytes) }
    func feedHistory(_ bytes: [UInt8]) { history.append(bytes) }
    func reset() { resets += 1 }
    func clearLocalView() { clears += 1 }
    func text() -> String { screen }
    var keys: [TerminalKey] = []
    func send(key: TerminalKey) { keys.append(key) }
    var onPasteRequest: (@MainActor (String) -> Void)?
    var pasted: [String] = []
    /// What the paste sends through `onInput` (the real surface brackets in the engine; this one does not).
    func paste(text: String) {
        pasted.append(text)
        onInput?(Array(PasteText(text).normalized.utf8))
    }
    var isScrolledAway = false
    var onScrolledAwayChange: (@MainActor (Bool) -> Void)?
    var scrolledToLive = 0
    func scrollToLive() {
        scrolledToLive += 1
        isScrolledAway = false
        onScrolledAwayChange?(false)
    }
    var screen = "screen text"
}

@MainActor final class FakeTerminalControl: TerminalSessionControl {
    enum Call: Equatable {
        case attach(WireID), detach(WireID), input([UInt8]), resize(Int, Int)
    }
    var calls: [Call] = []
    var deviceID: String?

    func attach(_ terminal: TerminalSessionModel) { calls.append(.attach(terminal.sessionID)) }
    func detach(_ terminal: TerminalSessionModel) { calls.append(.detach(terminal.sessionID)) }
    func sendInput(_ bytes: [UInt8], to sessionID: WireID) { calls.append(.input(bytes)) }
    func resize(_ sessionID: WireID, columns: Int, rows: Int) { calls.append(.resize(columns, rows)) }
}

@MainActor @Suite struct TerminalSessionModelTests {
    let surface = FakeSurface()
    let control = FakeTerminalControl()
    let info = SessionInfo(sessionID: WireID.makeV7(), state: .running, cols: 80, rows: 24, outSeq: 0, createdAt: 1,
                           name: "zsh", cwd: "/Users/me/project")
    let clock = Date(timeIntervalSince1970: 1_800_000_000)

    private func model() -> TerminalSessionModel {
        TerminalSessionModel(session: info, surface: surface, control: control, now: { [clock] in clock })
    }

    @Test func openAttachesAndReplayFillsTheGridAsHistory() {
        let model = model()
        model.open()
        #expect(control.calls == [.attach(info.sessionID)])
        #expect(model.link == .connecting)
        #expect(model.capsuleText == "Connecting to the host…")

        model.receive(.replay(sessionID: info.sessionID, seq: 0, bytes: Data("$ ls\r\n".utf8)))
        model.receive(.output(sessionID: info.sessionID, seq: 7, bytes: Data("a b\r\n".utf8)))
        model.receive(.output(sessionID: WireID.makeV7(), seq: 0, bytes: Data("other".utf8)))
        #expect(surface.history == [Array("$ ls\r\n".utf8)])
        #expect(surface.live == [Array("a b\r\n".utf8)])
        #expect(model.link == .live)
        #expect(model.capsuleText == nil)
        #expect(control.calls.last == .resize(80, 24), "going live gives the host this window's size (AD-8)")
    }

    @Test func snapshotResetsThenFeedsChunksAsHistory() {
        let model = model()
        model.open()
        model.receive(.snapshotBegin(SnapshotBegin(sessionID: info.sessionID, snapSeq: 9, cols: 100, rows: 30)))
        model.receive(.snapshotChunk(sessionID: info.sessionID, bytes: Data("screen".utf8)))
        #expect(surface.resets == 1, "SnapshotBegin resets the grid")
        #expect(surface.history == [Array("screen".utf8)])
    }

    @Test func typingAndResizingReachTheHostOnceLive() {
        let model = model()
        model.open()
        surface.onInput?(Array("x".utf8))
        surface.onResize?(90, 30)
        model.receive(.replay(sessionID: info.sessionID, seq: 0, bytes: Data()))
        surface.onInput?(Array("ls\r".utf8))
        surface.onResize?(120, 40)
        surface.onResize?(120, 40)
        model.focused()
        #expect(control.calls == [.attach(info.sessionID), .resize(80, 24), .input(Array("x".utf8)),
                                  .input(Array("ls\r".utf8)), .resize(120, 40), .resize(80, 24)],
                "input is held until live, then sent in order; resize waits for live, repeats are skipped, focus re-sends")
    }

    @Test func heldInputIsCappedAndNamesTheHost() {
        let model = TerminalSessionModel(session: info, surface: surface, control: control, hostName: "Smoke Mac",
                                         now: { [clock] in clock })
        var refused = 0
        model.onInputRefused = { refused += 1 }
        model.open()
        #expect(model.capsuleText == "Connecting to Smoke Mac…")
        surface.onInput?(Array(repeating: 0x61, count: 200))
        surface.onInput?(Array(repeating: 0x62, count: 100))
        #expect(control.calls == [.attach(info.sessionID)], "nothing leaves while connecting")
        #expect(refused == 1, "over 256 bytes the keystroke is refused (warning haptic), never cut")
        #expect(model.queuedText == "1 key queued")
        model.receive(.replay(sessionID: info.sessionID, seq: 0, bytes: Data()))
        #expect(control.calls.last == .input(Array(repeating: 0x61, count: 200)))
        #expect(model.queuedText == nil)
    }

    @Test func closeDetachesAndStopsForwarding() {
        let model = model()
        model.open()
        model.close()
        surface.onInput?(Array("y".utf8))
        #expect(control.calls == [.attach(info.sessionID), .detach(info.sessionID)])
        #expect(surface.onInput == nil)
    }

    @Test func exitShowsTheFooterAndStopsInput() {
        let model = model()
        model.open()
        model.receive(.replay(sessionID: info.sessionID, seq: 0, bytes: Data()))
        model.receive(.sessionUpdate(SessionUpdate(sessionID: info.sessionID, state: .exited, exitReason: .processExited,
                                                   exitCode: 1)))
        let time = clock.formatted(date: .omitted, time: .shortened)
        #expect(model.footerText == "Exited with status 1 at \(time)")
        let before = control.calls.count
        surface.onInput?(Array("z".utf8))
        #expect(control.calls.count == before)
        #expect(model.outputText() == "screen text")
    }

    @Test func aSessionGoneFromTheHostEndsTheWindow() {
        let model = model()
        model.open()
        model.receive(.error(ProtocolError(code: TetherError.sessionNotFound.wireCode, message: "gone", fatal: false,
                                           ref: info.sessionID.string)))
        #expect(model.exit?.code == nil)
        #expect(model.footerText?.hasPrefix("Exited at ") == true)
    }

    /// The end time comes from watching the session end, never from when this device learned it: TSP carries no
    /// `ended_at`, so a session already ended when first listed shows no time rather than a wrong one.
    @Test func aSessionAlreadyEndedWhenListedShowsNoInventedTime() {
        var exited = info
        exited.state = .exited
        exited.exitReason = .processExited
        exited.exitCode = 0
        let opened = TerminalSessionModel(session: exited, surface: surface, control: control, hostName: "MBA13M5",
                                          now: { [clock] in clock })
        #expect(opened.footerText == "Exited with status 0")

        let refreshed = model()
        refreshed.open()
        refreshed.refresh(exited)
        #expect(refreshed.footerText == "Exited with status 0")

        var restarted = info
        restarted.state = .exited
        restarted.exitReason = .hostRestarted
        let past = TerminalSessionModel(session: restarted, surface: surface, control: control, hostName: "MBA13M5",
                                        now: { [clock] in clock })
        #expect(past.footerText == "Ended when MBA13M5 restarted")
    }

    /// After a host restart the host no longer holds an ended session (`session.not_found` on `Attach`): instead of a
    /// blank grid the terminal says why its output is gone. An ended session the host still holds replays as usual.
    @Test func anEndedSessionTheHostNoLongerHoldsSaysItsOutputIsGone() {
        var restarted = info
        restarted.state = .exited
        restarted.exitReason = .hostRestarted
        let model = TerminalSessionModel(session: restarted, surface: surface, control: control, hostName: "MBA13M5",
                                         now: { [clock] in clock })
        model.open()
        #expect(model.unavailableOutputText == nil, "not before the host has answered")
        model.receive(.error(ProtocolError(code: TetherError.sessionNotFound.wireCode, message: "gone", fatal: false,
                                           ref: info.sessionID.string)))
        #expect(model.unavailableOutputText
                == "This session ended when MBA13M5 restarted; its output is no longer available.")

        var ended = info
        ended.state = .exited
        ended.exitReason = .processExited
        let other = TerminalSessionModel(session: ended, surface: surface, control: control, hostName: "MBA13M5",
                                         now: { [clock] in clock })
        other.open()
        other.receive(.error(ProtocolError(code: TetherError.sessionNotFound.wireCode, message: "gone", fatal: false,
                                           ref: info.sessionID.string)))
        #expect(other.unavailableOutputText == "This session's output is no longer available on MBA13M5.")

        let kept = TerminalSessionModel(session: ended, surface: surface, control: control, hostName: "MBA13M5",
                                        now: { [clock] in clock })
        kept.open()
        kept.receive(.replay(sessionID: info.sessionID, seq: 0, bytes: Data("$ exit\r\n".utf8)))
        #expect(kept.unavailableOutputText == nil)
        #expect(kept.link == .live)
    }

    /// Tether Remote (story 5.1): an ended session opened after its host restarted is listed (exited) but refused on
    /// `Attach` (`session.not_found`). The host has answered; no output will ever come, so the capsule must not stay
    /// on "Connecting to {host}…" over the "Exited" footer.
    @Test func anAttachRefusedForAnEndedSessionEndsTheConnectingState() {
        var exited = info
        exited.state = .exited
        exited.exitCode = 0
        let model = TerminalSessionModel(session: exited, surface: surface, control: control, hostName: "MBA13M5",
                                         now: { [clock] in clock })
        model.open()
        model.willAttach(from: nil)
        model.refresh(exited)
        #expect(model.link == .connecting, "the attach is still to come")
        model.receive(.error(ProtocolError(code: TetherError.sessionNotFound.wireCode, message: "gone", fatal: false,
                                           ref: info.sessionID.string)))
        #expect(model.footerText?.hasPrefix("Exited with status 0") == true)
        #expect(model.link == .live)
        #expect(model.capsuleText == nil)
    }

    @Test func connectionLossShowsTheCapsuleAfterTheGraceAndReattachResets() async throws {
        let model = TerminalSessionModel(session: info, surface: surface, control: control,
                                         timing: .init(grace: .milliseconds(100)), now: { [clock] in clock })
        model.open()
        model.receive(.output(sessionID: info.sessionID, seq: 0, bytes: Data("a".utf8)))
        model.connectionLost()
        #expect(model.capsuleText == nil, "no chrome during the 1 s grace")
        // The grace runs on the main actor: under a loaded parallel run it can fire late, so wait for it (bounded)
        // instead of a fixed 300 ms.
        let deadline = ContinuousClock.now + .seconds(5)
        while model.capsuleText == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.capsuleText == "Reconnecting…")
        model.willAttach()
        #expect(model.link == .reconnecting)
        #expect(surface.resets == 1, "the Mac's reattach from 0 resets the grid")
    }

    private func liveModel(timing: TerminalSessionModel.Timing = .init(grace: .zero),
                           now: @escaping @MainActor () -> Date) -> TerminalSessionModel {
        let model = TerminalSessionModel(session: info, surface: surface, control: control, hostName: "Studio Mac",
                                         timing: timing, now: now)
        model.open()
        model.willAttach(from: nil)
        model.receive(.replay(sessionID: info.sessionID, seq: 0, bytes: Data("$ \n".utf8)))
        return model
    }

    /// The host restarted while the phone was away: it answers again, but the session is gone. No output will ever
    /// come, so the capsule must not stay on "Reconnecting…" over the "Exited" footer.
    @Test func aSessionGoneAfterReconnectEndsTheReconnectingState() {
        let model = liveModel(now: { [clock] in clock })
        model.connectionLost()
        #expect(model.capsuleText == "Reconnecting…")
        model.resuming()
        model.refresh(nil)
        #expect(model.footerText?.hasPrefix("Exited at ") == true)
        #expect(model.link == .live)
        #expect(model.capsuleText == nil)
    }

    @Test func aSessionThatExitedWhileAwayEndsTheReconnectingState() {
        let model = liveModel(now: { [clock] in clock })
        model.connectionLost()
        var exited = info
        exited.state = .exited
        exited.exitCode = 0
        model.refresh(exited)
        #expect(model.footerText?.hasPrefix("Exited with status 0") == true)
        #expect(model.link == .live)
        #expect(model.capsuleText == nil)
    }

    @Test func aSessionGoneWhileTheHostIsOfflineEndsTheOfflineState() {
        let model = liveModel(now: { [clock] in clock })
        model.connectionLost()
        model.hostUnreachable(true)
        model.refresh(nil)
        #expect(model.link == .live)
    }

    @Test func aResumeKeepsTheGridSendsTheQueueOnceAndSaysNothingWasLost() {
        let model = liveModel(now: { [clock] in clock })
        let resets = surface.resets
        model.connectionLost()
        #expect(model.capsuleText == "Reconnecting…")
        surface.onInput?(Array("ls\r".utf8))
        surface.onInput?(Array("x".utf8))
        #expect(model.queuedText == "2 keys queued")
        model.cancelQueue()
        #expect(model.queuedText == nil, "Cancel discards the queue")
        surface.onInput?(Array("pwd\r".utf8))

        model.resuming()
        model.receive(.replay(sessionID: info.sessionID, seq: 3, bytes: Data("missed\n".utf8)))
        model.receive(.output(sessionID: info.sessionID, seq: 10, bytes: Data("live".utf8)))
        #expect(surface.resets == resets, "the grid is continued, not repainted")
        #expect(surface.history.last == Array("missed\n".utf8))
        #expect(model.link == .live)
        #expect(model.notice == .resumed)
        #expect(model.capsuleText == "Resumed. Nothing was lost.")
        #expect(control.calls.filter { $0 == .input(Array("pwd\r".utf8)) }.count == 1)
        #expect(!control.calls.contains(.input(Array("ls\r".utf8))))
        #expect(model.offset == 14)
        #expect(model.lineFeeds == 2)
    }

    @Test func aShortGapWithNothingMissedIsSilentAndALongOneIsNot() {
        var now = clock
        let model = liveModel(now: { now })
        model.connectionLost()
        model.resuming()
        model.receive(.replay(sessionID: info.sessionID, seq: 3, bytes: Data()))
        #expect(model.link == .live)
        #expect(model.capsuleText == nil, "replay empty and gap < 10 s: silent")

        model.connectionLost()
        now = clock.addingTimeInterval(11)
        model.resuming()
        model.receive(.replay(sessionID: info.sessionID, seq: 3, bytes: Data()))
        #expect(model.notice == .resumed, "a gap over 10 s earns the capsule")
    }

    @Test func outputBeyondTheRingIsMarkedNeverHidden() {
        let model = liveModel(now: { [clock] in clock })
        let resets = surface.resets
        model.connectionLost()
        model.resuming()
        model.receive(.snapshotBegin(SnapshotBegin(sessionID: info.sessionID, snapSeq: 5000, cols: 80, rows: 24,
                                                   lineFeeds: 51)))
        model.receive(.snapshotChunk(sessionID: info.sessionID, bytes: Data("\u{1b}[H\u{1b}[2Jscreen".utf8)))
        model.receive(.replay(sessionID: info.sessionID, seq: 5000, bytes: Data()))
        #expect(surface.resets == resets, "what was shown stays in the scrollback")
        let marker = surface.history.map { String(decoding: $0, as: UTF8.self) }.first { $0.contains("──") }
        #expect(marker?.contains("── 50 lines not available ──") == true)
        #expect(model.notice == .trimmed)
        #expect(model.capsuleText == "Resumed. Some older output was trimmed.")
        #expect(model.offset == 5000 && model.lineFeeds == 51)
        #expect(TerminalSessionModel.gapMarker(lines: nil) == "── Earlier output not available ──")
        #expect(TerminalSessionModel.gapMarker(lines: 0) == "── Earlier output not available ──")
    }

    @Test func anUnreachableHostDisablesInputAndComesBackOnItsOwn() {
        let model = liveModel(now: { [clock] in clock })
        var refused = 0
        model.onInputRefused = { refused += 1 }
        model.connectionLost()
        surface.onInput?(Array("a".utf8))
        model.hostUnreachable(true)
        #expect(model.capsuleText == "Studio Mac is asleep or offline. Tether reconnects when it's back.")
        #expect(model.queuedText == nil)
        surface.onInput?(Array("b".utf8))
        #expect(refused == 1, "input is disabled")
        model.hostUnreachable(false)
        #expect(model.link == .reconnecting)
        model.resuming()
        model.receive(.replay(sessionID: info.sessionID, seq: 3, bytes: Data("z".utf8)))
        #expect(model.link == .live)
        #expect(!control.calls.contains(.input(Array("a".utf8))))
    }

    /// A relaunch on an exited session: the host's record comes before the attach, which must still resume from the
    /// cached cursor instead of wiping the screen.
    @Test func anExitedSessionOpenedFromTheCacheKeepsItsCursor() throws {
        let model = liveModel(now: { [clock] in clock })
        let cache = try #require(model.cacheRecord(hostID: "h1"))
        let restored = TerminalSessionModel(session: info, surface: FakeSurface(), control: control, cached: cache)
        var exited = info
        exited.state = .exited
        restored.refresh(exited)
        #expect(restored.restoredCursor == cache.cursor)
        #expect(restored.link == .connecting, "the first attach is still to come")
    }

    @Test func theCachedScreenShowsAtOnceAndKnowsItsCursor() throws {
        let model = liveModel(now: { [clock] in clock })
        model.receive(.output(sessionID: info.sessionID, seq: 3, bytes: Data("hello\n".utf8)))
        let cache = try #require(model.cacheRecord(hostID: "h1"))
        #expect(cache.cursor == 9 && cache.exact && cache.bytes == Data("$ \nhello\n".utf8) && cache.lineFeeds == 2)

        let fresh = FakeSurface()
        let restored = TerminalSessionModel(session: info, surface: fresh, control: control, cached: cache)
        #expect(fresh.history == [Array("$ \nhello\n".utf8)])
        #expect(restored.showsCachedScreen)
        #expect(restored.restoredCursor == 9)
        #expect(restored.capsuleText == "Connecting to the host…")

        var inexact = cache
        inexact.exact = false
        let shown = TerminalSessionModel(session: info, surface: FakeSurface(), control: control, cached: inexact)
        #expect(shown.showsCachedScreen && shown.restoredCursor == nil, "a trimmed cache is shown, not resumed from")
    }

    @Test func clearIsLocal() {
        let model = model()
        model.open()
        model.clearLocalView()
        #expect(surface.clears == 1)
        #expect(control.calls == [.attach(info.sessionID)])
    }

    @Test func titleFallsBackToTheDirectory() {
        var unnamed = info
        unnamed.name = nil
        let model = TerminalSessionModel(session: unnamed, surface: surface, control: control)
        #expect(model.title == "project")
    }
}

@Suite struct TerminalThemeTests {
    @Test func palettesMatchDesignTokens() {
        #expect(TerminalTheme.day.background == TerminalRGB(red: 0xFB, green: 0xFB, blue: 0xF8))
        #expect(TerminalTheme.night.background == TerminalRGB(red: 0x0F, green: 0x12, blue: 0x15))
        #expect(TerminalTheme.night.cursor == TerminalRGB("#3CCFC2"))
        #expect(TerminalTheme.day.ansi.count == 16)
        #expect(TerminalTheme.night.ansi.count == 16)
        #expect(TerminalTheme.forAppearance(dark: true) == .night)
        #expect(TerminalTheme.forAppearance(dark: false) == .day)
    }

    @Test func fontSizeStaysBetween9And28() {
        #expect(TerminalFontSize.bigger(13) == 14)
        #expect(TerminalFontSize.smaller(13) == 12)
        #expect(TerminalFontSize.bigger(28) == 28)
        #expect(TerminalFontSize.smaller(9) == 9)
        #expect(TerminalFontSize.clamped(40) == 28)
    }
}

@Suite struct PairingQRCodeTests {
    let uri = "tether://pair?v=1&host=abc&spki=AAAA&addrs=192.168.1.2&port=7341&otp=BBBB&exp=1800000000"

    @Test func symbolIsSquareWithFinderPatterns() throws {
        let modules = try #require(PairingQRCode.modules(for: uri))
        #expect(modules.count >= 21 && (modules.count - 21) % 4 == 0, "QR versions are 21 + 4k modules")
        #expect(modules.allSatisfy { $0.count == modules.count })
        let n = modules.count
        for (r, c) in [(0, 0), (0, n - 1), (n - 1, 0)] {
            #expect(modules[r][c], "finder pattern corner at \(r),\(c)")
        }
    }

    @Test func imageIsBlackOnWhiteWithAFourModuleQuietZone() throws {
        let modules = try #require(PairingQRCode.modules(for: uri))
        let image = try #require(PairingQRCode.image(for: uri, moduleSize: 4))
        let side = (modules.count + 8) * 4
        #expect(image.width == side && image.height == side)
        let data = try #require(image.dataProvider?.data as Data?)
        let row = image.bytesPerRow
        func pixel(_ x: Int, _ y: Int) -> UInt8 { data[y * row + x] }
        for i in 0..<side {
            for border in 0..<16 {   // 4 modules × 4 px on every side
                #expect(pixel(i, border) == 255 && pixel(border, i) == 255
                        && pixel(i, side - 1 - border) == 255 && pixel(side - 1 - border, i) == 255)
                if pixel(i, border) != 255 { return }
            }
        }
        #expect(pixel(16, 16) == 0, "the first module (finder corner) is black")
        let values = Set(data)
        #expect(values == [0, 255])
    }
}
