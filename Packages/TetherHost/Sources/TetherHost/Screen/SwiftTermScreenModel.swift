import Foundation
import SwiftTerm

/// What a screen shows, in host-owned types: comparable across two models (story 1.4 AC 7).
public struct ScreenDump: Sendable, Equatable {
    /// One screen row.
    public struct Row: Sendable, Equatable {
        /// Right-trimmed text; unwritten cells read as spaces.
        public var text: String
        /// SGR parameters per cell up to the last cell that shows anything; unwritten cells without a visible
        /// style are `""`.
        public var sgr: [String]
    }

    public var cols: Int
    public var rows: Int
    public var lines: [Row]
    /// 0-based cursor row on the screen.
    public var cursorRow: Int
    /// 0-based cursor column.
    public var cursorColumn: Int
    /// True while the alternate screen buffer is active.
    public var alternateBuffer: Bool
    /// DECTCEM reset (`ESC[?25l`).
    public var cursorHidden: Bool
    /// DECCKM (`ESC[?1h`).
    public var applicationCursor: Bool
    /// DECKPAM (`ESC=`).
    public var applicationKeypad: Bool
    /// Mode 2004.
    public var bracketedPaste: Bool
    /// 0-based scroll region (DECSTBM) of the active buffer, inclusive.
    public var scrollTop: Int
    public var scrollBottom: Int
}

/// Headless screen model of a host session, backed by SwiftTerm.
/// This is the only host file allowed to import SwiftTerm (AD-15); it exposes host-owned types only.
public final class SwiftTermScreenModel {
    /// Columns of a freshly created screen.
    public static let defaultColumns = 80

    /// Rows of a freshly created screen.
    public static let defaultRows = 24

    public private(set) var columns: Int
    public private(set) var rows: Int

    /// The terminal holds its delegate weakly: keep it here.
    private let delegate = ReplySink()
    private let terminal: Terminal

    public init(columns: Int = SwiftTermScreenModel.defaultColumns, rows: Int = SwiftTermScreenModel.defaultRows) {
        self.columns = columns
        self.rows = rows
        terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: columns, rows: rows))
    }

    /// Terminal options handed to the headless SwiftTerm terminal.
    public var terminalOptions: TerminalOptions {
        TerminalOptions(cols: columns, rows: rows)
    }

    /// The window title the program last set (OSC 0 or OSC 2), if any.
    public var title: String? { delegate.title }

    /// Parses PTY output.
    public func feed(_ data: Data) {
        guard !data.isEmpty else { return }
        terminal.feed(byteArray: [UInt8](data))
    }

    /// Resizes the screen.
    public func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0 else { return }
        self.columns = columns
        self.rows = rows
        terminal.resize(cols: columns, rows: rows)
    }

    /// A VT byte stream that, fed to a terminal of the same size, reproduces the current screen and the modes a
    /// full-screen program sets, so the live output after `snap_seq` renders as on the host:
    /// 1. select the active buffer (`?1049h`/`?1049l`), reset the scroll region and origin mode, clear;
    /// 2. the contents with SGR, without colour or palette sequences (the client keeps its own theme);
    /// 3. DECCKM, DECKPAM/DECKPNM, bracketed paste, DECTCEM, the scroll region when not full-screen;
    /// 4. the cursor position.
    ///
    /// The normal-buffer contents behind an active alternate buffer are not restored.
    public func repaint() -> Data {
        let captured = terminal.contentSnapshot(region: .history(maximumScrollbackRows: -1))
        // Same rows, but no palette and no default colours: `ansiRepresentation()` then emits no OSC 4/10/11.
        let snapshot = TerminalContentSnapshot(
            inputState: captured.inputState, bufferKind: captured.bufferKind, dimensions: captured.dimensions,
            capturedRange: captured.capturedRange, liveTopRow: captured.liveTopRow, rows: captured.rows,
            cursorRow: captured.cursorRow, cursorColumn: captured.cursorColumn)
        let modes = modeState()
        func flag(_ mode: Int, _ on: Bool) -> String { "\u{1b}[?\(mode)\(on ? "h" : "l")" }
        var text = snapshot.bufferKind == .alt ? "\u{1b}[?1049h" : "\u{1b}[?1049l"
        text += "\u{1b}[r\u{1b}[?6l\u{1b}[H\u{1b}[2J"
        text += snapshot.ansiRepresentation()
        text += flag(1, modes.applicationCursor)
        text += modes.applicationKeypad ? "\u{1b}=" : "\u{1b}>"
        text += flag(2004, modes.bracketedPaste)
        text += flag(25, !modes.cursorHidden)
        if modes.scrollTop != 0 || modes.scrollBottom != snapshot.dimensions.rows - 1 {
            text += "\u{1b}[\(modes.scrollTop + 1);\(modes.scrollBottom + 1)r"
        }
        let cursor = cursorPosition(snapshot)
        text += "\u{1b}[\(cursor.row + 1);\(cursor.column + 1)H"
        return Data(text.utf8)
    }

    private func modeState() -> (applicationCursor: Bool, applicationKeypad: Bool, bracketedPaste: Bool,
                                 cursorHidden: Bool, scrollTop: Int, scrollBottom: Int) {
        let input = terminal.inputStateSnapshot()
        let buffer = terminal.buffer
        return (input.applicationCursor, input.applicationKeypad, input.bracketedPasteMode, delegate.cursorHidden,
                buffer.scrollTop, buffer.scrollBottom)
    }

    /// The current screen as host-owned values.
    public func screenDump() -> ScreenDump {
        let snapshot = terminal.contentSnapshot(region: .history(maximumScrollbackRows: -1))
        let lines = snapshot.rows.map { row in
            var sgr = row.cells.map { cell in
                let visible = !cell.isBlank || cell.attribute.bg != Attribute.empty.bg
                    || cell.attribute.style.contains(.inverse) || cell.attribute.style.contains(.underline)
                    || cell.attribute.style.contains(.crossedOut)
                return visible ? cell.attribute.sgrParameters() : ""
            }
            while sgr.last == "" { sgr.removeLast() }
            var text = row.text
            while text.last == " " { text.removeLast() }
            return ScreenDump.Row(text: text, sgr: sgr)
        }
        let cursor = cursorPosition(snapshot)
        let modes = modeState()
        return ScreenDump(cols: snapshot.dimensions.cols, rows: snapshot.dimensions.rows, lines: lines,
                          cursorRow: cursor.row, cursorColumn: cursor.column,
                          alternateBuffer: snapshot.bufferKind == .alt, cursorHidden: modes.cursorHidden,
                          applicationCursor: modes.applicationCursor, applicationKeypad: modes.applicationKeypad,
                          bracketedPaste: modes.bracketedPaste, scrollTop: modes.scrollTop,
                          scrollBottom: modes.scrollBottom)
    }

    private func cursorPosition(_ snapshot: TerminalContentSnapshot) -> (row: Int, column: Int) {
        let row = min(max(snapshot.cursorRow - snapshot.liveTopRow, 0), max(snapshot.dimensions.rows - 1, 0))
        let column = min(max(snapshot.cursorColumn, 0), max(snapshot.dimensions.cols - 1, 0))
        return (row, column)
    }
}

/// Drops what the terminal would send back to the program (device reports, query answers): the host model only
/// mirrors the screen; the attached client's terminal answers queries. Tracks DECTCEM, which SwiftTerm reports only
/// through these callbacks, and the window title.
private final class ReplySink: TerminalDelegate {
    var cursorHidden = false
    var title: String?

    func send(source: Terminal, data: ArraySlice<UInt8>) {}
    func showCursor(source: Terminal) { cursorHidden = false }
    func hideCursor(source: Terminal) { cursorHidden = true }
    func setTerminalTitle(source: Terminal, title: String) { self.title = title }
}
