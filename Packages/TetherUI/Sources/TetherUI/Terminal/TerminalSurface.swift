#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// A key the app sends on the owner's behalf (iOS accessory bar). Arrows follow the terminal's cursor-key mode.
public enum TerminalKey: Sendable, Equatable {
    case escape, tab, up, down, left, right
    case text(String)
}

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

    /// Sends `key` as if typed: the bytes come back through `onInput`.
    func send(key: TerminalKey)

    #if os(macOS)
    /// The view to put in a window.
    var view: NSView { get }
    #elseif os(iOS)
    /// The view to put on screen; it takes the software keyboard when it becomes first responder.
    var view: UIView { get }
    /// Shown above the software keyboard (the accessory bar); `nil` hides it (hardware keyboard).
    var inputAccessory: UIView? { get set }
    /// Ctrl applies to the next typed character only, then resets (`onModifierReset`).
    var controlModifier: Bool { get set }
    /// Alt (Meta, an Esc prefix) applies to the next typed character only, then resets.
    var metaModifier: Bool { get set }
    /// A one-shot modifier was consumed by a typed character.
    var onModifierReset: (@MainActor () -> Void)? { get set }
    /// Pastes the system clipboard (bracketed when the program asked for it).
    func paste()
    /// Shows (true) or dismisses (false) the software keyboard.
    func setKeyboardVisible(_ visible: Bool)
    #endif
}
