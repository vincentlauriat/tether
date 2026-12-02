import Foundation

/// The app shell for a window (EXPERIENCE.md, information architecture): the iPhone tab bar with a stack, or the
/// iPad split view (sessions sidebar + terminal detail). Pure, so the rule is tested without UIKit.
public enum ShellLayout: Sendable, Equatable {
    /// Tab bar + navigation stack (iPhone, and any window at compact width: Slide Over, narrow split).
    case stack
    /// `NavigationSplitView`: sessions grouped by host and Settings in the sidebar, the terminal as detail.
    case split
}

/// A window's horizontal size class, without SwiftUI or UIKit (the app maps its environment value).
public enum WidthClass: Sendable, Equatable {
    case compact
    case regular
    /// Not resolved yet (first layout pass): treated as compact, the layout every device can show.
    case unspecified
}

public enum ShellLayoutPolicy {
    /// Regular width gets the split view; everything else the stack (story 2.6).
    public static func shell(width: WidthClass) -> ShellLayout {
        width == .regular ? .split : .stack
    }
}

/// Sidebar-order navigation for the hardware-keyboard shortcuts (EXPERIENCE.md, terminal interaction): ⌘1 to ⌘9
/// pick session n, ⌘[ and ⌘] the previous and next one. `order` is the sessions as the sidebar lists them, host by
/// host.
public enum SessionOrder {
    /// ⌘n (1-based): the n-th session, or `nil` when fewer are listed.
    public static func numbered<ID: Equatable>(_ number: Int, in order: [ID]) -> ID? {
        guard number >= 1, number <= order.count else { return nil }
        return order[number - 1]
    }

    /// ⌘] (`offset` 1) and ⌘[ (`offset` -1), wrapping at both ends. With no current session (or one no longer
    /// listed), ⌘] opens the first and ⌘[ the last.
    public static func neighbor<ID: Equatable>(of current: ID?, offset: Int, in order: [ID]) -> ID? {
        guard !order.isEmpty else { return nil }
        guard let current, let index = order.firstIndex(of: current) else {
            return offset >= 0 ? order.first : order.last
        }
        let count = order.count
        return order[((index + offset) % count + count) % count]
    }
}
