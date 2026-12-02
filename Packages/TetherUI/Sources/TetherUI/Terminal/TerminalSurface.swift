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

    /// The grid the view would hold at its current size and font: `size`, unless a grid is pinned.
    var fittingSize: (columns: Int, rows: Int) { get }

    /// Another client owns the session's size (AD-8): the grid stays at these (columns, rows), letter-boxed in the
    /// view or scaled down to fit it, never reflowed, and the terminal answers no queries (the owner's does). `nil`:
    /// the grid follows the view.
    var pinnedGrid: (columns: Int, rows: Int)? { get set }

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
    /// The grid the view would hold changed to (columns, rows), for example after a window resize or a font change.
    /// While a grid is pinned it reports the fitting size, not the pinned grid.
    var onResize: (@MainActor (_ columns: Int, _ rows: Int) -> Void)? { get set }
    /// The host program put text on the clipboard (OSC 52), in live output only: a write inside replayed history is
    /// dropped, and OSC 52 reads are never answered (the device clipboard is not the host's to read).
    var onClipboardCopy: (@MainActor (String) -> Void)? { get set }

    /// The owner asked to paste `text` on iOS (edit menu, ⌘V, the accessory bar). Set, the surface pastes nothing
    /// itself: the model applies the paste policy (confirmation) and calls `paste(text:)`. Unset, the surface pastes
    /// at once. The Mac keeps its own ⌘V paste and never calls it.
    var onPasteRequest: (@MainActor (String) -> Void)? { get set }
    /// Sends `text` as a paste: wrapped in bracketed paste when the program enabled mode 2004, control bytes blanked;
    /// the bytes come back through `onInput`.
    func paste(text: String)

    /// The view is scrolled up, away from the live bottom of the output.
    var isScrolledAway: Bool { get }
    /// `isScrolledAway` changed.
    var onScrolledAwayChange: (@MainActor (Bool) -> Void)? { get set }
    /// Scrolls back to the live bottom.
    func scrollToLive()

    var theme: TerminalTheme { get set }
    /// Points, clamped to `TerminalFontSize.range`.
    var fontSize: Double { get set }
    /// Option sends Meta (Esc prefix) instead of composing characters.
    var optionAsMeta: Bool { get set }

    /// Sends `key` as if typed: the bytes come back through `onInput`.
    func send(key: TerminalKey)

    #if os(macOS)
    /// The terminal view itself: it takes the keys (first responder).
    var view: NSView { get }
    /// The view to put in a window: it holds `view` and letter-boxes a pinned grid.
    var hostView: NSView { get }
    #elseif os(iOS)
    /// The terminal view itself; it takes the software keyboard when it becomes first responder.
    var view: UIView { get }
    /// The view to put on screen: it holds `view` and letter-boxes or scales down a pinned grid.
    var hostView: UIView { get }
    /// Shown above the software keyboard (the accessory bar); `nil` hides it (hardware keyboard).
    var inputAccessory: UIView? { get set }
    /// Ctrl applies to the next typed character only, then resets (`onModifierReset`).
    var controlModifier: Bool { get set }
    /// Alt (Meta, an Esc prefix) applies to the next typed character only, then resets.
    var metaModifier: Bool { get set }
    /// A one-shot modifier was consumed by a typed character.
    var onModifierReset: (@MainActor () -> Void)? { get set }
    /// Pastes the system clipboard through `onPasteRequest` (the accessory bar's Paste key).
    func paste()
    /// A pinch ended on a new font size (already applied): the app keeps it for this device.
    var onFontSizeCommitted: (@MainActor (Double) -> Void)? { get set }
    /// What VoiceOver reads for the terminal (summary, Lines rotor, Read new output, Read screen); `nil` leaves the
    /// view's default.
    var accessibilityReader: (any TerminalAccessibilityReader)? { get set }
    /// Shows (true) or dismisses (false) the software keyboard.
    func setKeyboardVisible(_ visible: Bool)
    #endif
}

#if os(iOS)
/// The terminal's VoiceOver content (EXPERIENCE.md, accessibility floor): the raw grid is not read cell by cell.
@MainActor
public protocol TerminalAccessibilityReader: AnyObject {
    /// The summary header: session, status, last command.
    var summary: String { get }
    /// The screen and scrollback, line by line (the Lines rotor).
    func lines() -> [String]
    /// "Read new output": the output since the owner's last input, capped, with the count of what was skipped.
    func newOutputAnnouncement() -> String
    /// "Read screen".
    func screenAnnouncement() -> String
}
#endif
