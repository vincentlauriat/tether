import SwiftTerm

/// `TerminalSurface` backed by a headless SwiftTerm terminal.
/// This is the only client file allowed to import SwiftTerm (AD-15).
@MainActor
public final class SwiftTermSurface: TerminalSurface {
    private let terminal: Terminal
    private let delegate = SurfaceDelegate()

    public init(columns: Int = 80, rows: Int = 24) {
        terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: columns, rows: rows))
    }

    public var size: (columns: Int, rows: Int) {
        (terminal.cols, terminal.rows)
    }

    public func feed(_ bytes: [UInt8]) {
        terminal.feed(byteArray: bytes)
    }

    public func reset() {
        terminal.resetToInitialState()
    }
}

private final class SurfaceDelegate: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}
}
