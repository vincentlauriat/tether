import Foundation
import SwiftTerm
import Synchronization
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
import UniformTypeIdentifiers
#endif

/// `TerminalSurface` over SwiftTerm. This is the only client file allowed to import SwiftTerm (AD-15).
///
/// On macOS and iOS it wraps SwiftTerm's `TerminalView`, so the grid takes its size from the view's frame. On iOS it
/// also owns the touch layer of EXPERIENCE.md#terminal-interaction that SwiftTerm does not provide: long-press
/// selection with a loupe and draggable handles, the edit menu, two-finger arrows, pinch font size, and the
/// VoiceOver summary. Tap, one-finger scroll and mouse reporting stay SwiftTerm's.
@MainActor
public final class SwiftTermSurface: TerminalSurface {
    public var onInput: (@MainActor ([UInt8]) -> Void)?
    public var onResize: (@MainActor (_ columns: Int, _ rows: Int) -> Void)?
    public var onClipboardCopy: (@MainActor (String) -> Void)?
    public var onPasteRequest: (@MainActor (String) -> Void)?
    public var onScrolledAwayChange: (@MainActor (Bool) -> Void)?
    public private(set) var isScrolledAway = false

    private let terminalView: TetherTerminalView
    private let delegate = ViewDelegate()
    private let container = GridContainer()
    /// The last fitting size seen, so a pinned surface reports only real changes of its view.
    private var lastFit: (columns: Int, rows: Int)?

    public var size: (columns: Int, rows: Int) {
        let dimensions = terminalView.terminalDimensions
        return (dimensions.cols, dimensions.rows)
    }

    public var fittingSize: (columns: Int, rows: Int) {
        guard pinnedGrid != nil else { return size }
        return fit(in: container.layoutSize)
    }

    public var pinnedGrid: (columns: Int, rows: Int)? {
        didSet {
            if let grid = pinnedGrid, let old = oldValue, grid == old { return }
            if pinnedGrid == nil, oldValue == nil { return }
            terminalView.answersQueries = pinnedGrid == nil
            layoutGrid()
        }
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
            // A pinned grid keeps its cells: the frame follows the new font, and the fitting size may change.
            if pinnedGrid != nil { layoutGrid() }
        }
    }

    public var optionAsMeta: Bool {
        get { terminalView.optionAsMetaKey }
        set { terminalView.optionAsMetaKey = newValue }
    }

    public func send(key: TerminalKey) {
        Self.send(key, to: terminalView)
    }

    public func paste(text: String) {
        let normalized = PasteText(text).normalized
        guard !normalized.isEmpty else { return }
        // SwiftTerm brackets the text when the program enabled mode 2004 and blanks control bytes (ESC included);
        // the bytes reach `onInput` like typing.
        terminalView.pasteText(normalized)
    }

    public func scrollToLive() {
        terminalView.scroll(toPosition: 1)
        updateScrolledAway()
    }

    // MARK: - Grid layout (AD-8)

    /// SwiftTerm's cell size, from its own optimal frame for the current grid.
    private var cellSize: CGSize {
        let dimensions = terminalView.terminalDimensions
        let optimal = terminalView.getOptimalFrameSize()
        return CGSize(width: max(1, optimal.width / CGFloat(max(dimensions.cols, 1))),
                      height: max(1, optimal.height / CGFloat(max(dimensions.rows, 1))))
    }

    /// The grid `area` holds at the current font.
    private func fit(in area: CGSize) -> (columns: Int, rows: Int) {
        let cell = cellSize
        return (max(1, Int(area.width / cell.width)), max(1, Int(area.height / cell.height)))
    }

    /// Lays the terminal out in the container: filling it, or at the pinned grid, centred and scaled down when it
    /// does not fit (`GridContainer.place`). A pinned surface reports changes of its fitting size through `onResize`.
    fileprivate func layoutGrid() {
        let area = container.layoutSize
        guard area.width > 0, area.height > 0 else { return }
        guard let grid = pinnedGrid else {
            container.place(terminalView, frame: CGRect(origin: .zero, size: area), scale: 1, framed: false)
            lastFit = size
            return
        }
        let fit = fit(in: area)
        // SwiftTerm floors frame / cell: half a spare cell lands on exactly the pinned grid.
        var cell = cellSize
        var needed = CGSize.zero
        for _ in 0..<3 {
            needed = CGSize(width: (CGFloat(grid.columns) + 0.5) * cell.width,
                            height: (CGFloat(grid.rows) + 0.5) * cell.height)
            let scale = min(1, area.width / needed.width, area.height / needed.height)
            let origin = CGPoint(x: (area.width - needed.width * scale) / 2, y: (area.height - needed.height * scale) / 2)
            container.place(terminalView, frame: CGRect(origin: origin, size: needed), scale: scale, framed: true)
            if size == grid { break }
            cell = cellSize
        }
        if let lastFit, lastFit == fit { return }
        let reported = lastFit != nil
        lastFit = fit
        if reported { onResize?(fit.columns, fit.rows) }
    }

    /// The terminal's own grid changed: reported only when it follows the view (a pinned grid is not this view's).
    fileprivate func gridChanged(columns: Int, rows: Int) {
        guard pinnedGrid == nil else { return }
        lastFit = (columns, rows)
        onResize?(columns, rows)
    }

    /// The owner pasted through the view (⌘V, edit menu, accessory bar): the request goes to the app when it
    /// handles pastes, else the surface pastes at once.
    fileprivate func pasteRequested(_ text: String) {
        if let onPasteRequest { onPasteRequest(text) } else { paste(text: text) }
    }

    fileprivate func updateScrolledAway() {
        let away = terminalView.isScrolledAwayFromBottom
        guard away != isScrolledAway else { return }
        isScrolledAway = away
        onScrolledAwayChange?(away)
    }

    /// OSC 52 writes arrive on the main queue after the bytes that carried them were parsed; writes from replayed
    /// history are dropped (a reopened terminal never overwrites the clipboard with stale text).
    fileprivate func clipboardWrite(_ content: Data) {
        guard !terminalView.replayClipboardFence, let text = String(data: content, encoding: .utf8),
              !text.isEmpty else { return }
        onClipboardCopy?(text)
    }

    #if os(macOS)
    public init(columns: Int = 80, rows: Int = 24, fontSize: Double = TerminalFontSize.macDefault) {
        self.fontSize = TerminalFontSize.clamped(fontSize)
        terminalView = TetherTerminalView(frame: .zero, font: Self.font(size: self.fontSize),
                                          options: TerminalOptions(cols: columns, rows: rows))
        delegate.surface = self
        terminalView.terminalDelegate = delegate
        terminalView.optionAsMetaKey = true
        // ⌘V on the Mac stays SwiftTerm's own paste (bracketed when asked for): the Mac has no confirmation sheet.
        container.install(terminalView)
        container.onLayout = { [weak self] in self?.layoutGrid() }
        apply(theme)
    }

    public var view: NSView { terminalView }
    public var hostView: NSView { container }

    private func apply(_ theme: TerminalTheme) {
        terminalView.installColors(theme.ansi.map(Self.color))
        terminalView.nativeBackgroundColor = Self.nsColor(theme.background)
        terminalView.nativeForegroundColor = Self.nsColor(theme.foreground)
        terminalView.caretColor = Self.nsColor(theme.cursor)
        terminalView.selectedTextBackgroundColor = Self.nsColor(theme.selection)
        container.frameColor = Self.nsColor(theme.foreground).withAlphaComponent(0.3).cgColor
    }

    /// SF Mono through the system monospaced design: nothing bundled (UXD-5).
    private static func font(size: Double) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private static func nsColor(_ rgb: TerminalRGB) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255, blue: CGFloat(rgb.blue) / 255,
                alpha: 1)
    }
    #else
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
        terminalView.onPaste = { [weak self] text in self?.pasteRequested(text) }
        terminalView.onSwipeKey = { [weak self] key in
            guard let self else { return }
            Self.send(key, to: self.terminalView)
        }
        terminalView.onPinchEnded = { [weak self] size in
            guard let self, size != self.fontSize else { return }
            self.fontSize = size
            self.onFontSizeCommitted?(self.fontSize)
        }
        terminalView.currentFontSize = { [weak self] in self?.fontSize ?? TerminalFontSize.phoneDefault }
        terminalView.onScroll = { [weak self] in self?.updateScrolledAway() }
        container.install(terminalView)
        container.onLayout = { [weak self] in self?.layoutGrid() }
        apply(theme)
    }

    isolated deinit {
        for observer in modifierObservers { NotificationCenter.default.removeObserver(observer) }
    }

    public var view: UIView { terminalView }
    public var hostView: UIView { container }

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
    public var onFontSizeCommitted: (@MainActor (Double) -> Void)?

    public var accessibilityReader: (any TerminalAccessibilityReader)? {
        get { terminalView.reader }
        set { terminalView.reader = newValue }
    }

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
        container.frameColor = Self.uiColor(theme.foreground).withAlphaComponent(0.3).cgColor
    }

    /// SF Mono through the system monospaced design: nothing bundled (UXD-5).
    private static func font(size: Double) -> UIFont {
        UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private static func uiColor(_ rgb: TerminalRGB) -> UIColor {
        UIColor(red: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255, blue: CGFloat(rgb.blue) / 255, alpha: 1)
    }
    #endif

    private static func color(_ rgb: TerminalRGB) -> SwiftTerm.Color {
        SwiftTerm.Color(red: UInt16(rgb.red) * 257, green: UInt16(rgb.green) * 257, blue: UInt16(rgb.blue) * 257)
    }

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

/// SwiftTerm's view, changed where Tether needs it:
/// - answers the terminal engine generates while parsing replayed output (device attributes, cursor position…) are
///   dropped, so reopening or resuming a terminal never types stale answers into the session. The engine answers
///   through `send(source: Terminal, …)` synchronously inside `feed`, which is when the flag is set; what the owner
///   types reaches the delegate by another path and is never dropped, even while a replay is drawing;
/// - OSC 52 writes reach the delegate later, through the main queue: `replayClipboardFence` stays up until the
///   main queue has run past the replay's own clipboard callbacks, so those are dropped and later live ones are not;
/// - on iOS every paste goes to `onPaste` (the paste policy) instead of straight to the PTY.
private final class TetherTerminalView: TerminalView {
    private let replaying = Atomic<Bool>(false)
    private let pinned = Atomic<Bool>(false)
    private var replaysInFlight = 0

    /// False while another client owns the size (a pinned grid): the owner's terminal answers, two would flap it.
    var answersQueries: Bool {
        get { !pinned.load(ordering: .sequentiallyConsistent) }
        set { pinned.store(!newValue, ordering: .sequentiallyConsistent) }
    }
    var onPaste: (@MainActor (String) -> Void)?

    var replayClipboardFence: Bool { replaysInFlight > 0 }

    func feedReplaying(_ bytes: [UInt8]) {
        replaysInFlight += 1
        replaying.store(true, ordering: .sequentiallyConsistent)
        feed(byteArray: bytes[...])
        replaying.store(false, ordering: .sequentiallyConsistent)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.replaysInFlight -= 1 }
        }
    }

    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {
        guard !replaying.load(ordering: .sequentiallyConsistent), !pinned.load(ordering: .sequentiallyConsistent) else {
            return
        }
        super.send(source: source, data: data)
    }

    #if os(macOS)
    var isScrolledAwayFromBottom: Bool { canScroll && scrollPosition < 1 }
    #else
    var onSwipeKey: (@MainActor (TerminalKey) -> Void)?
    var onPinchEnded: (@MainActor (Double) -> Void)?
    var currentFontSize: (@MainActor () -> Double)?
    var onScroll: (@MainActor () -> Void)?
    weak var reader: (any TerminalAccessibilityReader)?

    private var swipe = TwoFingerSwipe()
    private weak var pinchRecognizer: UIPinchGestureRecognizer?
    private weak var twoFingerRecognizer: UIPanGestureRecognizer?
    private var pinchBase: Double = TerminalFontSize.phoneDefault
    private var loupe: UITextLoupeSession?
    private var editMenu: UIEditMenuInteraction?
    /// The selection this view made (long-press, handles, Select line), in buffer cells; end inclusive.
    private var selectionAnchor: Position?
    private var selectionHead: Position?
    /// The one-finger drag that moves a selection handle.
    private weak var handleRecognizer: UIPanGestureRecognizer?
    private var rotorIndex: Int?

    override init(frame: CGRect, font: UIFont? = nil, options: TerminalOptions) {
        super.init(frame: frame, font: font, options: options)
        installGestures()
    }

    required init?(coder: NSCoder) { nil }

    override var contentOffset: CGPoint {
        didSet { onScroll?() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        onScroll?()
    }

    /// The live bottom is out of view (by more than half a row).
    var isScrolledAwayFromBottom: Bool {
        let bottom = contentSize.height - bounds.height + adjustedContentInset.bottom
        return bottom > 0 && contentOffset.y < bottom - cell.height / 2
    }

    override func paste(_ sender: Any?) {
        guard let onPaste else { return super.paste(sender) }
        // Reading the general pasteboard shows iOS's paste permission when the text came from another app.
        if let text = UIPasteboard.general.string, !text.isEmpty { onPaste(text) }
    }

    // MARK: Gestures (EXPERIENCE.md#terminal-interaction)

    private func installGestures() {
        // SwiftTerm's long-press only shows a bare menu; ours starts a selection at the cell.
        for recognizer in gestureRecognizers ?? [] where recognizer is UILongPressGestureRecognizer {
            removeGestureRecognizer(recognizer)
        }
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
        longPress.minimumPressDuration = 0.45
        addGestureRecognizer(longPress)

        let handles = UIPanGestureRecognizer(target: self, action: #selector(handleDragged(_:)))
        handles.maximumNumberOfTouches = 1
        handles.delegate = self
        addGestureRecognizer(handles)
        handleRecognizer = handles
        panGestureRecognizer.require(toFail: handles)

        // One finger scrolls (or is the wheel of a mouse-tracking program, SwiftTerm's); two fingers are arrows.
        panGestureRecognizer.maximumNumberOfTouches = 1
        let twoFingers = UIPanGestureRecognizer(target: self, action: #selector(twoFingerPanned(_:)))
        twoFingers.minimumNumberOfTouches = 2
        twoFingers.maximumNumberOfTouches = 2
        twoFingers.delegate = self
        addGestureRecognizer(twoFingers)
        twoFingerRecognizer = twoFingers

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)
        pinchRecognizer = pinch

        let menu = UIEditMenuInteraction(delegate: self)
        addInteraction(menu)
        editMenu = menu
    }

    @objc private func twoFingerPanned(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            swipe = TwoFingerSwipe()
        case .changed:
            let travel = recognizer.translation(in: self)
            let scale = pinchRecognizer.map { $0.state == .began || $0.state == .changed ? Double($0.scale) : 1 } ?? 1
            for key in swipe.update(dx: travel.x, dy: travel.y, scale: scale) { onSwipeKey?(key) }
        default:
            break
        }
    }

    /// The grid keeps its size during the pinch (a scaled preview); the font changes once, on release.
    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            pinchBase = currentFontSize?() ?? TerminalFontSize.phoneDefault
            // A pure pinch may never start the two-finger pan: forget the previous gesture's arrows.
            if let pan = twoFingerRecognizer, pan.state != .began, pan.state != .changed { swipe = TwoFingerSwipe() }
        case .changed:
            guard !swipe.hasSentKeys else {
                transform = .identity
                return
            }
            let target = TerminalFontSize.pinched(from: pinchBase, scale: Double(recognizer.scale))
            let preview = CGFloat(target / pinchBase)
            transform = CGAffineTransform(scaleX: preview, y: preview)
        case .ended:
            transform = .identity
            guard !swipe.hasSentKeys else { return }
            let size = TerminalFontSize.pinched(from: pinchBase, scale: Double(recognizer.scale))
            onPinchEnded?(size)
            UIAccessibility.post(notification: .announcement, argument: "\(Self.points(size)) points")
        default:
            transform = .identity
        }
    }

    private static func points(_ size: Double) -> String {
        size.rounded() == size ? String(Int(size)) : String(format: "%.1f", size)
    }

    /// Long-press: a selection starts at the cell, with the loupe while the finger moves; release shows the menu.
    @objc private func longPressed(_ recognizer: UILongPressGestureRecognizer) {
        let point = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            let hit = cell(at: point)
            selectionAnchor = hit
            selectionHead = hit
            applySelection()
            loupe = UITextLoupeSession.begin(at: point, fromSelectionWidgetView: nil, in: self)
        case .changed:
            selectionHead = cell(at: point)
            applySelection()
            loupe?.move(to: point, withCaretRect: CGRect(x: point.x, y: point.y, width: 2, height: cell.height),
                        trackingCaret: false)
        case .ended:
            loupe?.invalidate()
            loupe = nil
            presentMenu(at: point)
        default:
            loupe?.invalidate()
            loupe = nil
        }
    }

    /// A one-finger drag that starts on a selection handle moves that end of the selection.
    @objc private func handleDragged(_ recognizer: UIPanGestureRecognizer) {
        let point = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            loupe = UITextLoupeSession.begin(at: point, fromSelectionWidgetView: nil, in: self)
        case .changed:
            let hit = cell(at: point)
            selectionHead = hit
            applySelection()
            loupe?.move(to: point, withCaretRect: CGRect(x: point.x, y: point.y, width: 2, height: cell.height),
                        trackingCaret: false)
        case .ended:
            loupe?.invalidate()
            loupe = nil
            presentMenu(at: point)
        default:
            loupe?.invalidate()
            loupe = nil
        }
    }

    private var orderedSelection: (start: Position, end: Position)? {
        guard let anchor = selectionAnchor, let head = selectionHead else { return nil }
        let headFirst = head.row < anchor.row || (head.row == anchor.row && head.col < anchor.col)
        return headFirst ? (head, anchor) : (anchor, head)
    }

    private func applySelection() {
        guard let (start, end) = orderedSelection else { return }
        // SwiftTerm's end is exclusive except in the last column.
        let columns = terminalDimensions.cols
        setSelectionRange(start: start, end: Position(col: min(end.col + 1, columns - 1), row: end.row))
        setNeedsDisplay()
    }

    private func presentMenu(at point: CGPoint) {
        guard hasActiveSelection else { return }
        editMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

    /// The cell under `point` (view coordinates, so the scrollback row), with SwiftTerm's own cell metrics.
    private func cell(at point: CGPoint) -> Position {
        let size = cell
        let dimensions = terminalDimensions
        let col = min(max(0, Int(point.x / size.width)), max(0, dimensions.cols - 1))
        let row = max(0, Int(point.y / size.height))
        return Position(col: col, row: row)
    }

    /// SwiftTerm's cell size: the advance of "W" and ascent + descent + leading, snapped to the pixel grid.
    private var cell: CGSize {
        let normal = font
        let scale = max(traitCollection.displayScale, 1)
        let width = "W".size(withAttributes: [.font: normal]).width
        let ctFont = normal as CTFont
        let height = ceil(CTFontGetAscent(ctFont) + CTFontGetDescent(ctFont) + CTFontGetLeading(ctFont))
        return CGSize(width: max(1, (width * scale).rounded() / scale), height: max(1, ceil(height * scale) / scale))
    }

    private func copySelection(plain: Bool) {
        guard let text = getSelection() else { return }
        if plain {
            UIPasteboard.general.string = text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0.reversed().drop { $0 == " " }.reversed()) }.joined(separator: "\n")
        } else {
            // The text, plus an RTF flavour in the terminal's font for rich editors.
            var item: [String: Any] = [UTType.utf8PlainText.identifier: text]
            let attributed = NSAttributedString(string: text, attributes: [.font: font])
            if let rtf = try? attributed.data(from: NSRange(location: 0, length: attributed.length),
                                              documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
                item[UTType.rtf.identifier] = rtf
            }
            UIPasteboard.general.items = [item]
        }
        clearOwnSelection()
    }

    private func selectLine() {
        guard let row = orderedSelection?.start.row ?? selectionAnchor?.row else { return }
        selectionAnchor = Position(col: 0, row: row)
        selectionHead = Position(col: max(0, terminalDimensions.cols - 1), row: row)
        applySelection()
    }

    private func clearOwnSelection() {
        clearSelection()
        selectionAnchor = nil
        selectionHead = nil
        setNeedsDisplay()
    }

    // MARK: VoiceOver (EXPERIENCE.md#accessibility-floor): a summary, a Lines rotor, two read actions.

    override var accessibilityLabel: String? {
        get { reader?.summary ?? super.accessibilityLabel }
        set { super.accessibilityLabel = newValue }
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            guard reader != nil else { return super.accessibilityCustomActions }
            return [
                UIAccessibilityCustomAction(name: "Read new output") { [weak self] _ in
                    self?.announce(self?.reader?.newOutputAnnouncement())
                    return true
                },
                UIAccessibilityCustomAction(name: "Read screen") { [weak self] _ in
                    self?.announce(self?.reader?.screenAnnouncement())
                    return true
                },
            ]
        }
        set { super.accessibilityCustomActions = newValue }
    }

    override var accessibilityCustomRotors: [UIAccessibilityCustomRotor]? {
        get {
            guard reader != nil else { return super.accessibilityCustomRotors }
            let rotor = UIAccessibilityCustomRotor(name: "Lines") { [weak self] predicate in
                MainActor.assumeIsolated { self?.moveLine(predicate.searchDirection) }
            }
            return [rotor]
        }
        set { super.accessibilityCustomRotors = newValue }
    }

    private func moveLine(_ direction: UIAccessibilityCustomRotor.Direction) -> UIAccessibilityCustomRotorItemResult? {
        guard let lines = reader?.lines(), !lines.isEmpty else { return nil }
        // The rotor starts from the bottom (the newest line) and moves through screen and scrollback.
        let current = min(rotorIndex ?? lines.count, lines.count)
        let next = direction == .previous ? current - 1 : current + 1
        guard lines.indices.contains(next) else { return nil }
        rotorIndex = next
        announce(lines[next].isEmpty ? "Blank" : lines[next])
        return UIAccessibilityCustomRotorItemResult(targetElement: self, targetRange: nil)
    }

    private func announce(_ text: String?) {
        guard let text else { return }
        UIAccessibility.post(notification: .announcement, argument: text)
    }
    #endif
}

#if os(iOS)
extension TetherTerminalView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // The two-finger swipe and the pinch watch the same fingers; `TwoFingerSwipe` decides which one acts.
        (recognizer is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
            || (recognizer is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === handleRecognizer else { return super.gestureRecognizerShouldBegin(recognizer) }
        // The handle drag starts only on one end of this view's selection (within two cells); that end moves.
        guard hasActiveSelection, let (start, end) = orderedSelection else { return false }
        let hit = cell(at: recognizer.location(in: self))
        func distance(_ position: Position) -> Int? {
            let columns = abs(position.col - hit.col), rows = abs(position.row - hit.row)
            return columns <= 2 && rows <= 1 ? columns + rows * 100 : nil
        }
        let toStart = distance(start), toEnd = distance(end)
        guard toStart != nil || toEnd != nil else { return false }
        if let toStart, toStart < (toEnd ?? .max) {
            (selectionAnchor, selectionHead) = (end, start)
        } else {
            (selectionAnchor, selectionHead) = (start, end)
        }
        return true
    }
}

extension TetherTerminalView: @MainActor UIEditMenuInteractionDelegate {
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        UIMenu(children: [
            UIAction(title: "Copy") { [weak self] _ in self?.copySelection(plain: false) },
            UIAction(title: "Copy as plain text") { [weak self] _ in self?.copySelection(plain: true) },
            UIAction(title: "Paste") { [weak self] _ in
                self?.clearOwnSelection()
                self?.paste(nil)
            },
            UIAction(title: "Select line") { [weak self] _ in
                guard let self else { return }
                self.selectLine()
                let point = interaction.location(in: self)
                DispatchQueue.main.async { self.presentMenu(at: point) }
            },
        ])
    }
}
#endif

@MainActor
private final class ViewDelegate: TerminalViewDelegate {
    weak var surface: SwiftTermSurface?

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        surface?.onInput?(Array(data))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        surface?.gridChanged(columns: newCols, rows: newRows)
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        surface?.clipboardWrite(content)
    }

    func scrolled(source: TerminalView, position: Double) {
        surface?.updateScrolledAway()
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// What `SwiftTermSurface.hostView` is: the terminal fills it, or sits at a pinned grid in the middle, framed by a
/// hairline and scaled down when the grid does not fit (AD-8: a non-owner letter-boxes the owner's grid).
/// On iOS the scale goes on an inner view (the pinch preview owns the terminal view's transform); on the Mac the
/// container's bounds are enlarged, AppKit's own zoom, so hit testing stays right.
@MainActor
private final class GridContainer: PlatformView {
    var onLayout: (@MainActor () -> Void)?
    var frameColor: CGColor? {
        didSet { borderLayer?.borderColor = frameColor }
    }
    private let border = PlatformView()
    #if os(iOS)
    private let scaler = UIView()
    #endif
    private var borderLayer: CALayer? { border.layer }

    /// The container's own size, before any scaling.
    var layoutSize: CGSize { frame.size }

    func install(_ terminal: PlatformView) {
        #if os(macOS)
        wantsLayer = true
        border.wantsLayer = true
        addSubview(border)
        addSubview(terminal)
        #else
        clipsToBounds = true
        scaler.addSubview(border)
        scaler.addSubview(terminal)
        addSubview(scaler)
        #endif
        borderLayer?.borderWidth = 1
        border.isHidden = true
    }

    /// Puts the terminal at `rect` (its origin where it shows in the container, its size unscaled) drawn at `scale`,
    /// with the hairline frame when `framed`.
    func place(_ terminal: PlatformView, frame rect: CGRect, scale: CGFloat, framed: Bool) {
        border.isHidden = !framed
        let inner = CGRect(origin: .zero, size: rect.size)
        #if os(macOS)
        let bounds = CGSize(width: layoutSize.width / scale, height: layoutSize.height / scale)
        if self.bounds.size != bounds { setBoundsSize(bounds) }
        let target = inner.offsetBy(dx: rect.minX / scale, dy: rect.minY / scale)
        if terminal.frame != target { terminal.frame = target }
        border.frame = target.insetBy(dx: -1 / scale, dy: -1 / scale)
        #else
        scaler.bounds = inner
        scaler.center = CGPoint(x: rect.minX + rect.width * scale / 2, y: rect.minY + rect.height * scale / 2)
        scaler.transform = CGAffineTransform(scaleX: scale, y: scale)
        if terminal.frame != inner { terminal.frame = inner }
        border.frame = inner.insetBy(dx: -1, dy: -1)
        #endif
    }

    #if os(macOS)
    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        onLayout?()
    }

    override func layout() {
        super.layout()
        onLayout?()
    }
    #else
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
    #endif
}

#if os(macOS)
private typealias PlatformView = NSView
#else
private typealias PlatformView = UIView
#endif
