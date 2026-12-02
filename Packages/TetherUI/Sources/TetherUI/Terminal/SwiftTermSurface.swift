import Foundation
import SwiftTerm
import Synchronization
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// `TerminalSurface` over SwiftTerm. This is the only client file allowed to import SwiftTerm (AD-15).
///
/// On macOS and iOS it wraps SwiftTerm's `TerminalView`, so the grid takes its size from the view's frame.
@MainActor
public final class SwiftTermSurface: TerminalSurface {
    public var onInput: (@MainActor ([UInt8]) -> Void)?
    public var onResize: (@MainActor (_ columns: Int, _ rows: Int) -> Void)?
    public var onClipboardCopy: (@MainActor (String) -> Void)?

    #if os(macOS)
    private let terminalView: TetherTerminalView
    private let delegate = ViewDelegate()

    public init(columns: Int = 80, rows: Int = 24, fontSize: Double = TerminalFontSize.macDefault) {
        self.fontSize = TerminalFontSize.clamped(fontSize)
        terminalView = TetherTerminalView(frame: .zero, font: Self.font(size: self.fontSize),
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
        terminalView.feedReplaying(bytes)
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

    public func send(key: TerminalKey) {
        Self.send(key, to: terminalView)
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
    private let terminalView: TetherTerminalView
    private let delegate = ViewDelegate()
    private var modifierObservers: [any NSObjectProtocol] = []

    public init(columns: Int = 80, rows: Int = 24, fontSize: Double = TerminalFontSize.phoneDefault) {
        self.fontSize = TerminalFontSize.clamped(fontSize)
        terminalView = TetherTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 480),
                                          font: Self.font(size: self.fontSize),
                                          options: TerminalOptions(cols: columns, rows: rows))
        delegate.surface = self
        terminalView.terminalDelegate = delegate
        terminalView.optionAsMetaKey = true
        // The accessory bar is the app's (EXPERIENCE.md); none until the app installs it.
        terminalView.inputAccessoryView = nil
        let center = NotificationCenter.default
        for name in [Notification.Name.terminalViewControlModifierReset, .terminalViewMetaModifierReset] {
            modifierObservers.append(center.addObserver(forName: name, object: terminalView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onModifierReset?() }
            })
        }
        apply(theme)
    }

    isolated deinit {
        for observer in modifierObservers { NotificationCenter.default.removeObserver(observer) }
    }

    public var view: UIView { terminalView }

    public var size: (columns: Int, rows: Int) {
        let dimensions = terminalView.terminalDimensions
        return (dimensions.cols, dimensions.rows)
    }

    public func feed(_ bytes: [UInt8]) {
        terminalView.feed(byteArray: bytes[...])
    }

    public func feedHistory(_ bytes: [UInt8]) {
        terminalView.feedReplaying(bytes)
    }

    public func reset() {
        terminalView.resetToInitialState()
        terminalView.clearScrollback()
    }

    public func clearLocalView() {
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

    public func send(key: TerminalKey) {
        Self.send(key, to: terminalView)
    }

    public var inputAccessory: UIView? {
        get { terminalView.inputAccessoryView }
        set {
            terminalView.inputAccessoryView = newValue
            if terminalView.isFirstResponder { terminalView.reloadInputViews() }
        }
    }

    public var controlModifier: Bool {
        get { terminalView.controlModifier }
        set { terminalView.controlModifier = newValue }
    }

    public var metaModifier: Bool {
        get { terminalView.metaModifier }
        set { terminalView.metaModifier = newValue }
    }

    public var onModifierReset: (@MainActor () -> Void)?

    public func paste() {
        terminalView.paste(nil)
    }

    public func setKeyboardVisible(_ visible: Bool) {
        if visible {
            _ = terminalView.becomeFirstResponder()
        } else {
            _ = terminalView.resignFirstResponder()
        }
    }

    private func apply(_ theme: TerminalTheme) {
        terminalView.installColors(theme.ansi.map(Self.color))
        // SwiftTerm paints the default background through the layer (the view itself stays non-opaque); the canvas
        // behind it is opaque in the same colour (DESIGN.md: the terminal canvas is always opaque).
        terminalView.nativeBackgroundColor = Self.uiColor(theme.background)
        terminalView.layer.backgroundColor = Self.uiColor(theme.background).cgColor
        terminalView.nativeForegroundColor = Self.uiColor(theme.foreground)
        terminalView.caretColor = Self.uiColor(theme.cursor)
        terminalView.selectedTextBackgroundColor = Self.uiColor(theme.selection)
    }

    /// SF Mono through the system monospaced design: nothing bundled (UXD-5).
    private static func font(size: Double) -> UIFont {
        UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private static func uiColor(_ rgb: TerminalRGB) -> UIColor {
        UIColor(red: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255, blue: CGFloat(rgb.blue) / 255, alpha: 1)
    }

    private static func color(_ rgb: TerminalRGB) -> SwiftTerm.Color {
        SwiftTerm.Color(red: UInt16(rgb.red) * 257, green: UInt16(rgb.green) * 257, blue: UInt16(rgb.blue) * 257)
    }
    #endif

    /// Arrows through SwiftTerm, so they follow the cursor-key mode the program set.
    private static func send(_ key: TerminalKey, to view: TerminalView) {
        switch key {
        case .escape: view.send([0x1B])
        case .tab: view.send([0x09])
        case .up: view.sendKeyUp()
        case .down: view.sendKeyDown()
        case .left: view.sendKeyLeft()
        case .right: view.sendKeyRight()
        case .text(let text): view.send(txt: text)
        }
    }
}

/// SwiftTerm's view with one change: answers the terminal engine generates while parsing replayed output (device
/// attributes, cursor position…) are dropped, so reopening or resuming a terminal never types stale answers into the
/// session. The engine answers through `send(source: Terminal, …)` synchronously inside `feed`, which is when the
/// flag is set; what the owner types reaches the delegate by another path and is never dropped, even while a replay
/// is drawing.
private final class TetherTerminalView: TerminalView {
    private let replaying = Atomic<Bool>(false)

    func feedReplaying(_ bytes: [UInt8]) {
        replaying.store(true, ordering: .sequentiallyConsistent)
        feed(byteArray: bytes[...])
        replaying.store(false, ordering: .sequentiallyConsistent)
    }

    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {
        guard !replaying.load(ordering: .sequentiallyConsistent) else { return }
        super.send(source: source, data: data)
    }
}

@MainActor
private final class ViewDelegate: TerminalViewDelegate {
    weak var surface: SwiftTermSurface?

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        surface?.onInput?(Array(data))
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
