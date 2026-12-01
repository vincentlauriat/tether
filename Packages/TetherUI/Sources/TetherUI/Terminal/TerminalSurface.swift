#if os(macOS)
import AppKit
#endif

/// Engine-neutral terminal view used by both clients (AD-15): feed bytes, reset, size, the input and resize
/// callbacks, theme, font size and a clipboard (OSC 52) hook. Only `SwiftTermSurface` implements it.
@MainActor
public protocol TerminalSurface: AnyObject {
    /// Current grid size as (columns, rows).
    var size: (columns: Int, rows: Int) { get }

    /// Feeds live PTY output; queries in it (device attributes, cursor position) are answered through `onInput`.
    func feed(_ bytes: [UInt8])

    /// Feeds output the host is replaying (Replay, snapshot): drawn the same way, but queries in it are not
    /// answered, so reopening a window never types stale answers into the session.
    func feedHistory(_ bytes: [UInt8])

    /// Clears the surface back to its initial state (screen, scrollback and modes).
    func reset()

    /// Clears the screen and the scrollback locally; nothing reaches the host (⌘K).
    func clearLocalView()

    /// The scrollback and the screen as plain text (Copy output).
    func text() -> String

    /// Bytes the user typed or pasted, or the terminal's answers to live queries.
    var onInput: (@MainActor ([UInt8]) -> Void)? { get set }
    /// The grid changed to (columns, rows), for example after a window resize or a font change.
    var onResize: (@MainActor (_ columns: Int, _ rows: Int) -> Void)? { get set }
    /// The host program put text on the clipboard (OSC 52).
    var onClipboardCopy: (@MainActor (String) -> Void)? { get set }

    var theme: TerminalTheme { get set }
    /// Points, clamped to `TerminalFontSize.range`.
    var fontSize: Double { get set }
    /// Option sends Meta (Esc prefix) instead of composing characters.
    var optionAsMeta: Bool { get set }

    #if os(macOS)
    /// The view to put in a window.
    var view: NSView { get }
    #endif
}
