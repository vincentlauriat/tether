/// Engine-neutral terminal view used by both clients (AD-15).
/// Later stories add repaint, input and resize callbacks, theme and clipboard hooks.
@MainActor
public protocol TerminalSurface: AnyObject {
    /// Current grid size as (columns, rows).
    var size: (columns: Int, rows: Int) { get }

    /// Feeds raw PTY output bytes to the surface.
    func feed(_ bytes: [UInt8])

    /// Clears the surface back to its initial state.
    func reset()
}
