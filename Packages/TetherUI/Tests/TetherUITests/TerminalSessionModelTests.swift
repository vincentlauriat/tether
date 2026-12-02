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
    #endif

    func feed(_ bytes: [UInt8]) { live.append(bytes) }
    func feedHistory(_ bytes: [UInt8]) { history.append(bytes) }
    func reset() { resets += 1 }
    func clearLocalView() { clears += 1 }
    func text() -> String { "screen text" }
    var keys: [TerminalKey] = []
    func send(key: TerminalKey) { keys.append(key) }
}

@MainActor final class FakeTerminalControl: TerminalSessionControl {
    enum Call: Equatable {
        case attach(WireID), detach(WireID), input([UInt8]), resize(Int, Int)
    }
    var calls: [Call] = []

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
        model.open()
        #expect(model.capsuleText == "Connecting to Smoke Mac…")
        surface.onInput?(Array(repeating: 0x61, count: 200))
        surface.onInput?(Array(repeating: 0x62, count: 100))
        #expect(control.calls == [.attach(info.sessionID)], "nothing leaves while connecting")
        model.receive(.replay(sessionID: info.sessionID, seq: 0, bytes: Data()))
        #expect(control.calls.last == .input(Array(repeating: 0x61, count: 200) + Array(repeating: 0x62, count: 56)))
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

    @Test func connectionLossShowsTheCapsuleAndReattachResets() {
        let model = model()
        model.open()
        model.receive(.output(sessionID: info.sessionID, seq: 0, bytes: Data("a".utf8)))
        model.connectionLost()
        #expect(model.capsuleText == "Reconnecting…")
        model.willAttach()
        #expect(model.link == .connecting)
        #expect(surface.resets == 1, "the link resets the grid before attaching from 0 again")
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
