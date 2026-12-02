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

/// A hinge's status as UIKit reports it (`UIHinge.Status`, iOS 27.1), without UIKit.
public enum HingeStatus: Sendable, Equatable {
    case unknown, closed, partiallyOpen, fullyOpen
}

/// One hinge reading: its status and, when known, its angle in radians.
public struct HingeReading: Sendable, Equatable {
    public var status: HingeStatus
    public var angle: Double?

    public init(status: HingeStatus, angle: Double? = nil) {
        self.status = status
        self.angle = angle
    }
}

/// Where the fold runs across the window: horizontal (the device held laptop-style, one half above the other) or
/// vertical (held like a book). UIKit reports no fold geometry, so the app derives it from the window's shape.
public enum FoldAxis: Sendable, Equatable {
    case horizontal, vertical
}

/// What a window shows (stories 2.6 and 2.7): its shell, and whether the terminal sits in the tabletop posture
/// (terminal above the hinge, the keyboard area below it, nothing across the fold).
public struct WindowLayout: Sendable, Equatable {
    public var shell: ShellLayout
    public var tabletop: Bool

    public init(shell: ShellLayout, tabletop: Bool = false) {
        self.shell = shell
        self.tabletop = tabletop
    }
}

extension ShellLayoutPolicy {
    /// A partially open hinge counts as tabletop between these angles (radians, 15° to 165°): outside them the
    /// device is practically closed or flat, whatever the status says.
    public static let tabletopAngles: ClosedRange<Double> = 0.26...2.88

    /// The window's layout (story 2.7): the shell from the size class (the inner display of an iPhone Duo is regular
    /// width, the outer one compact), plus the tabletop posture when the hinge is partially open and the fold runs
    /// horizontally across the window. No hinge (any device but a foldable, iOS 27.0), an unknown status, closed or
    /// fully open: the normal layout.
    public static func layout(width: WidthClass, hinge: HingeReading?, fold: FoldAxis) -> WindowLayout {
        let shell = shell(width: width)
        guard let hinge, hinge.status == .partiallyOpen, fold == .horizontal else { return WindowLayout(shell: shell) }
        if let angle = hinge.angle, !tabletopAngles.contains(angle) { return WindowLayout(shell: shell) }
        return WindowLayout(shell: shell, tabletop: true)
    }
}
