import Foundation
import Testing
@testable import TetherUI

@Suite struct PasteTextTests {
    @Test func fiveLinesPasteAtOnceSixAskFirst() {
        #expect(!PasteText("a\nb\nc\nd\ne").needsConfirmation)
        #expect(!PasteText("a\nb\nc\nd\ne\n").needsConfirmation, "a trailing line break opens no sixth line")
        #expect(PasteText("a\nb\nc\nd\ne\nf").needsConfirmation)
        #expect(PasteText("a\r\nb\r\nc\r\nd\r\ne\r\nf").lineCount == 6)
        #expect(PasteText("one line").lineCount == 1)
        #expect(PasteText("").lineCount == 0)
    }

    @Test func previewShowsTheFirstLinesAndCountsTheRest() {
        let text = (1...12).map { "line \($0)" }.joined(separator: "\n")
        let paste = PasteText(text)
        #expect(paste.preview == (1...8).map { "line \($0)" }.joined(separator: "\n"))
        #expect(paste.linesBeyondPreview == 4)
        #expect(PasteText("a\nb").linesBeyondPreview == 0)
    }

    @Test func lineBreaksBecomeReturn() {
        #expect(PasteText("a\nb\r\nc\rd").normalized == "a\rb\rc\rd")
    }
}

@Suite struct TwoFingerSwipeTests {
    @Test func oneArrowPer24PointsAlongTheFirstAxis() {
        var swipe = TwoFingerSwipe()
        #expect(swipe.update(dx: 5, dy: 1).isEmpty, "below the slop: no axis yet")
        #expect(swipe.update(dx: 23, dy: 4).isEmpty)
        #expect(swipe.update(dx: 25, dy: 30) == [.right], "the axis stays horizontal once chosen")
        #expect(swipe.update(dx: 60, dy: 0) == [.right])
        #expect(swipe.update(dx: 0, dy: 0) == [.left, .left], "coming back sends the opposite key")
        #expect(swipe.axis == .horizontal)
    }

    @Test func verticalSwipesAreUpAndDown() {
        var swipe = TwoFingerSwipe()
        #expect(swipe.update(dx: 2, dy: -50) == [.up, .up])
        #expect(swipe.update(dx: 2, dy: 26) == [.down, .down, .down])
    }

    @Test func aPinchSendsNoKeys() {
        var swipe = TwoFingerSwipe()
        #expect(swipe.update(dx: 30, dy: 0, scale: 1.2).isEmpty)
        #expect(swipe.isPinch)
        #expect(swipe.update(dx: 90, dy: 0, scale: 1).isEmpty, "once a pinch, always a pinch")
        #expect(!swipe.hasSentKeys)

        var steady = TwoFingerSwipe()
        #expect(steady.update(dx: 30, dy: 0, scale: 1.05) == [.right], "within the tolerance it is still a swipe")
        #expect(steady.hasSentKeys)
    }
}

@Suite struct TerminalFontTests {
    @Test func pinchScalesToTheHalfPointWithinTheRange() {
        #expect(TerminalFontSize.pinched(from: 12, scale: 1.5) == 18)
        #expect(TerminalFontSize.pinched(from: 12, scale: 1.1) == 13)
        #expect(TerminalFontSize.pinched(from: 12, scale: 1.13) == 13.5)
        #expect(TerminalFontSize.pinched(from: 12, scale: 5) == 28)
        #expect(TerminalFontSize.pinched(from: 12, scale: 0.1) == 9)
        #expect(TerminalFontSize.pinched(from: 12, scale: .nan) == 12)
    }

    @Test func theChosenSizeIsKeptForTheDevice() throws {
        let suite = "tether.tests.font.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let preference = TerminalFontPreference(suite: suite)
        #expect(preference.size == TerminalFontSize.phoneDefault)
        preference.save(17.5)
        #expect(TerminalFontPreference(suite: suite).size == 17.5)
        preference.save(80)
        #expect(TerminalFontPreference(suite: suite).size == 28)
    }
}

@Suite struct TerminalReaderTests {
    @Test func plainTextDropsEscapesAndRedrawnLines() {
        let bytes = Array("\u{1b}[1;32mok\u{1b}[0m done\r\n\u{1b}]0;title\u{07}10%\r50%\r100%\r\nab\u{08}c \r\n\u{1b}(Bend\n\n".utf8)
        #expect(TerminalPlainText.lines(bytes) == ["ok done", "100%", "ac", "end"])
        #expect(TerminalPlainText.lines(Array("\u{1b}P1$r\u{1b}\\x".utf8)) == ["x"])
        #expect(TerminalPlainText.lines([UInt8]()) == [])
    }

    @Test func readNewOutputCapsAt40LinesAndCountsTheRest() {
        var log = TerminalOutputLog()
        #expect(log.announcement == "No new output.")
        log.append(Array((1...55).map { "line \($0)\r\n" }.joined().utf8))
        let text = log.announcement
        #expect(text.hasPrefix("15 earlier lines skipped.\nline 16\n"))
        #expect(text.hasSuffix("line 55"))
        log.reset()
        log.append(Array("one\r\n".utf8))
        #expect(log.announcement == "one")
    }

    @Test func typedLinesIgnoreArrowsAndHonourBackspace() {
        var line = TypedLine()
        #expect(line.consume(Array("ls -lx".utf8)).isEmpty)
        #expect(line.consume([0x7F] + Array("a\u{1b}[A\u{1b}OB".utf8) + [0x0D]) == ["ls -la"])
        #expect(line.consume(Array("secret\u{03}\r".utf8)).isEmpty, "^C abandons the line")
        #expect(line.consume(Array("  \r".utf8)).isEmpty)
    }
}
