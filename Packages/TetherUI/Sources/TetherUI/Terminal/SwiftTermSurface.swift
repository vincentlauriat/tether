import Foundation
import SwiftTerm
#if os(macOS)
import AppKit
#endif

/// `TerminalSurface` over SwiftTerm. This is the only client file allowed to import SwiftTerm (AD-15).
///
/// On macOS it wraps SwiftTerm's `TerminalView`, so the grid takes its size from the view's frame. On iOS it is
/// still headless until E02 builds the iOS terminal view.
@MainActor
public final class SwiftTermSurface: TerminalSurface {
    public var onInput: (@MainActor ([UInt8]) -> Void)?
    public var onResize: (@MainActor (_ columns: Int, _ rows: Int) -> Void)?
    public var onClipboardCopy: (@MainActor (String) -> Void)?

    #if os(macOS)
    private let terminalView: TerminalView
    private let delegate = ViewDelegate()
    /// > 0 while history bytes are being parsed. SwiftTerm answers terminal queries through `DispatchQueue.main`,
    /// so the count drops back one main-queue turn after the feed: every answer the feed queued arrives first.
    fileprivate var historyDepth = 0

    public init(columns: Int = 80, rows: Int = 24, fontSize: Double = TerminalFontSize.macDefault) {
        self.fontSize = TerminalFontSize.clamped(fontSize)
        terminalView = TerminalView(frame: .zero, font: Self.font(size: self.fontSize),
                                    options: TerminalOptions(cols: columns, rows: rows))
        delegate.surface = self
        terminalView.terminalDelegate = delegate
        terminalView.optionAsMetaKey = true
        apply(theme)
    }

    public var view: NSView { terminalView }

    public var size: (columns: Int, rows: Int) {
        let dimensions = terminalView.terminalDimensions
        return (dimensions.cols, dimensions.rows)
    }

    public func feed(_ bytes: [UInt8]) {
        terminalView.feed(byteArray: bytes[...])
    }

    public func feedHistory(_ bytes: [UInt8]) {
        historyDepth += 1
        terminalView.feed(byteArray: bytes[...])
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.historyDepth -= 1 }
        }
    }

    public func reset() {
        terminalView.resetToInitialState()
        terminalView.clearScrollback()
    }

    public func clearLocalView() {
        // Home + erase display, then drop the scrollback; nothing is sent to the host.
        terminalView.feed(text: "\u{1b}[H\u{1b}[2J")
        terminalView.clearScrollback()
    }

    public func text() -> String {
        String(decoding: terminalView.getBufferAsData(kind: .normal), as: UTF8.self)
    }

    public var theme: TerminalTheme = .day {
        didSet { apply(theme) }
    }

    public var fontSize: Double {
        didSet {
            let clamped = TerminalFontSize.clamped(fontSize)
            if clamped != fontSize { fontSize = clamped; return }
            terminalView.font = Self.font(size: fontSize)
        }
    }

    public var optionAsMeta: Bool {
        get { terminalView.optionAsMetaKey }
        set { terminalView.optionAsMetaKey = newValue }
    }

    private func apply(_ theme: TerminalTheme) {
        terminalView.installColors(theme.ansi.map(Self.color))
        terminalView.nativeBackgroundColor = Self.nsColor(theme.background)
        terminalView.nativeForegroundColor = Self.nsColor(theme.foreground)
        terminalView.caretColor = Self.nsColor(theme.cursor)
        terminalView.selectedTextBackgroundColor = Self.nsColor(theme.selection)
    }

    /// SF Mono through the system monospaced design: nothing bundled (UXD-5).
    private static func font(size: Double) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private static func nsColor(_ rgb: TerminalRGB) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255, blue: CGFloat(rgb.blue) / 255,
                alpha: 1)
    }

    private static func color(_ rgb: TerminalRGB) -> SwiftTerm.Color {
        SwiftTerm.Color(red: UInt16(rgb.red) * 257, green: UInt16(rgb.green) * 257, blue: UInt16(rgb.blue) * 257)
    }
    #else
    private let terminal: Terminal
    private let delegate = HeadlessDelegate()

    public init(columns: Int = 80, rows: Int = 24, fontSize: Double = TerminalFontSize.macDefault) {
        self.fontSize = TerminalFontSize.clamped(fontSize)
        terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: columns, rows: rows))
    }

    public var size: (columns: Int, rows: Int) {
        (terminal.cols, terminal.rows)
    }

    public func feed(_ bytes: [UInt8]) {
        terminal.feed(byteArray: bytes)
    }

    public func feedHistory(_ bytes: [UInt8]) {
        terminal.feed(byteArray: bytes)
    }

    public func reset() {
        terminal.resetToInitialState()
    }

    public func clearLocalView() {
        terminal.feed(text: "\u{1b}[H\u{1b}[2J")
    }

    public func text() -> String {
        String(decoding: terminal.getBufferAsData(kind: .normal), as: UTF8.self)
    }

    public var theme: TerminalTheme = .day
    public var fontSize: Double
    public var optionAsMeta = true
    #endif
}

#if os(macOS)
@MainActor
private final class ViewDelegate: TerminalViewDelegate {
    weak var surface: SwiftTermSurface?

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard let surface, surface.historyDepth == 0 else { return }
        surface.onInput?(Array(data))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        surface?.onResize?(newCols, newRows)
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        surface?.onClipboardCopy?(String(decoding: content, as: UTF8.self))
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
#else
private final class HeadlessDelegate: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}
}
#endif
