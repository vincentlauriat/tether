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
    /// Tent posture (iPhone Duo folded into an A on its edges, the outer display facing the owner in landscape): the
    /// terminal alone, full screen, no keyboard and no bars, to watch a session.
    public var tent: Bool

    public init(shell: ShellLayout, tabletop: Bool = false, tent: Bool = false) {
        self.shell = shell
        self.tabletop = tabletop
        self.tent = tent
    }
}

extension ShellLayoutPolicy {
    /// A partially open hinge counts as tabletop between these angles (radians, 15° to 165°): outside them the
    /// device is practically closed or flat, whatever the status says.
    public static let tabletopAngles: ClosedRange<Double> = 0.26...2.88

    /// A hinge folded this far onto the outer display enters the tent (radians, 20° to 110°). Measured on an iPhone
    /// Duo (2026-12-03): tent reported `closed` at 33.6°, folded `closed` at 0°.
    public static let tentAngles: ClosedRange<Double> = 0.35...1.92
    /// Once in the tent, it holds over this wider range (12° to 125°), so a reading jittering at an edge does not
    /// toggle it.
    public static let tentHoldAngles: ClosedRange<Double> = 0.21...2.18

    /// The fold's axis from the screen the window is on (bounds follow the interface orientation). The iPhone Duo's
    /// inner display is two outer displays stacked: the fold halves its long side, so it runs horizontally when the
    /// screen is portrait-shaped (669×951 pt) and vertically, like a book, when it is landscape (951×669 pt).
    /// Measured on the device; the window's own shape is not used, since a Split View window can have any shape.
    public static func foldAxis(screenWidth: Double, screenHeight: Double) -> FoldAxis {
        screenHeight > screenWidth ? .horizontal : .vertical
    }

    /// The window's layout (story 2.7): the shell from the size class (the inner display of an iPhone Duo is regular
    /// width, the outer one compact), plus a posture:
    /// - tabletop when the inner display (regular width) is partially open within `tabletopAngles` and the fold runs
    ///   horizontally (a status without an angle counts as half open);
    /// - tent when the outer display (compact width) is landscape and the hinge reads `closed` within `tentAngles`
    ///   (`tentHoldAngles` when `wasTent`). The hinge reports `partiallyOpen` while unfolding, so that never counts.
    /// No hinge (any device but a foldable, iOS 27.0), an unknown status, closed flat or fully open: the normal layout.
    public static func layout(width: WidthClass, hinge: HingeReading?, fold: FoldAxis,
                              screenLandscape: Bool = false, wasTent: Bool = false) -> WindowLayout {
        let shell = shell(width: width)
        guard let hinge, let angle = hinge.angle ?? (hinge.status == .partiallyOpen ? 1.57 : nil) else {
            return WindowLayout(shell: shell)
        }
        // Tabletop is an inner-display posture (regular width); the outer display has no fold to sit on.
        if hinge.status == .partiallyOpen, width == .regular, fold == .horizontal, tabletopAngles.contains(angle) {
            return WindowLayout(shell: shell, tabletop: true)
        }
        if hinge.status == .closed, width == .compact, screenLandscape,
           (wasTent ? tentHoldAngles : tentAngles).contains(angle) {
            return WindowLayout(shell: shell, tent: true)
        }
        return WindowLayout(shell: shell)
    }
}

/// Holds a window's layout while the hinge moves (story 2.7): every change applies at once, except entering the tent
/// posture, which waits until the reading has held for `tentSettle`. Unfolding passes through the tent angles on the
/// outer display; a brief pass must not flash the tent layout.
@MainActor @Observable
public final class SettledWindowLayout {
    public private(set) var layout: WindowLayout
    /// False until the first proposal, which applies at once (a window opens in its posture, tent included).
    public private(set) var isSet = false
    @ObservationIgnored private let tentSettle: Duration
    @ObservationIgnored private var pending: Task<Void, Never>?

    public init(_ layout: WindowLayout = WindowLayout(shell: .stack), tentSettle: Duration = .milliseconds(500)) {
        self.layout = layout
        self.tentSettle = tentSettle
    }

    public func propose(_ next: WindowLayout) {
        pending?.cancel()
        pending = nil
        guard isSet else {
            isSet = true
            layout = next
            return
        }
        guard next != layout else { return }
        guard next.tent, !layout.tent else {
            layout = next
            return
        }
        let delay = tentSettle
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.layout = next
        }
    }
}
