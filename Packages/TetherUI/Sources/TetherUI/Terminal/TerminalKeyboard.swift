import Foundation
import Observation

/// A sticky accessory-bar modifier (EXPERIENCE.md, accessory bar): tap for one-shot, double-tap to lock, tap again
/// to release.
public struct StickyModifier: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case off
        /// Applies to the next typed character, then turns off.
        case oneShot
        /// Applies to every typed character until tapped again.
        case locked
    }

    /// Two taps closer than this lock the modifier.
    public static let doubleTapInterval: TimeInterval = 0.35

    public private(set) var state: State = .off
    private var lastTap: Date?

    public init() {}

    public var isArmed: Bool { state != .off }

    public mutating func tap(at now: Date) {
        switch state {
        case .off:
            state = .oneShot
        case .oneShot:
            let quick = lastTap.map { now.timeIntervalSince($0) <= Self.doubleTapInterval } ?? false
            state = quick ? .locked : .off
        case .locked:
            state = .off
        }
        lastTap = now
    }

    /// A typed character used the modifier: a one-shot turns off, a lock stays.
    public mutating func consumed() {
        if state == .oneShot { state = .off }
    }
}

/// The iOS accessory bar's model (story 2.2 AC5): which keys it shows, the sticky Ctrl and Alt, and arrow
/// auto-repeat. The bar's view sends keys through the surface, so arrows follow the program's cursor-key mode and
/// modifiers apply to the next typed character only (never to terminal answers or pastes).
@MainActor @Observable
public final class TerminalKeyboardModel {
    /// The bar's keys, in order (EXPERIENCE.md, component patterns).
    public enum Key: String, Sendable, CaseIterable, Identifiable {
        case escape, control, tab
        case up, down, left, right, alt, pipe, tilde, slash, dash, paste
        case dismiss

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .escape: "esc"
            case .control: "ctrl"
            case .tab: "tab"
            case .up: "↑"
            case .down: "↓"
            case .left: "←"
            case .right: "→"
            case .alt: "alt"
            case .pipe: "|"
            case .tilde: "~"
            case .slash: "/"
            case .dash: "-"
            case .paste: "Paste"
            case .dismiss: "Hide keyboard"
            }
        }

        /// The VoiceOver label.
        public var accessibilityLabel: String {
            switch self {
            case .escape: "Escape"
            case .control: "Control"
            case .tab: "Tab"
            case .up: "Up arrow"
            case .down: "Down arrow"
            case .left: "Left arrow"
            case .right: "Right arrow"
            case .alt: "Alt"
            case .pipe: "Vertical bar"
            case .tilde: "Tilde"
            case .slash: "Slash"
            case .dash: "Hyphen"
            case .paste: "Paste"
            case .dismiss: "Hide keyboard"
            }
        }

        /// Repeats while held.
        public var repeats: Bool { [.up, .down, .left, .right].contains(self) }

        /// The key the surface sends, for plain keys.
        public var terminalKey: TerminalKey? {
            switch self {
            case .escape: .escape
            case .tab: .tab
            case .up: .up
            case .down: .down
            case .left: .left
            case .right: .right
            case .pipe: .text("|")
            case .tilde: .text("~")
            case .slash: .text("/")
            case .dash: .text("-")
            case .control, .alt, .paste, .dismiss: nil
            }
        }
    }

    /// Fixed leading keys.
    public static let leading: [Key] = [.escape, .control, .tab]
    /// The scrolling middle group.
    public static let middle: [Key] = [.up, .down, .left, .right, .alt, .pipe, .tilde, .slash, .dash, .paste]
    /// The trailing key.
    public static let trailing: [Key] = [.dismiss]

    /// A held arrow repeats after this delay, then every `repeatInterval`.
    public static let repeatDelay: Duration = .milliseconds(450)
    public static let repeatInterval: Duration = .milliseconds(80)

    public private(set) var control = StickyModifier()
    public private(set) var alt = StickyModifier()

    @ObservationIgnored private weak var surface: (any TerminalSurface)?
    @ObservationIgnored private let now: @MainActor () -> Date

    public init(now: @escaping @MainActor () -> Date = { Date() }) {
        self.now = now
    }

    /// Wires the bar to `surface`: the surface's own one-shot modifiers follow the sticky state.
    public func bind(_ surface: any TerminalSurface) {
        self.surface = surface
        #if os(iOS)
        surface.onModifierReset = { [weak self, weak surface] in
            guard let surface else { return }
            self?.modifierConsumed(controlCleared: !surface.controlModifier, altCleared: !surface.metaModifier)
        }
        #endif
        sync()
    }

    /// Whether `key` shows as active (tinted with the accent).
    public func isActive(_ key: Key) -> Bool {
        switch key {
        case .control: control.isArmed
        case .alt: alt.isArmed
        default: false
        }
    }

    /// The owner tapped `key` (or a held arrow repeated).
    public func tap(_ key: Key) {
        switch key {
        case .control:
            control.tap(at: now())
            sync()
        case .alt:
            alt.tap(at: now())
            sync()
        case .paste:
            #if os(iOS)
            surface?.paste()
            #endif
        case .dismiss:
            #if os(iOS)
            surface?.setKeyboardVisible(false)
            #endif
        default:
            if let terminalKey = key.terminalKey { surface?.send(key: terminalKey) }
        }
    }

    /// The surface applied a one-shot modifier to a typed character and cleared it: release one-shots, re-arm locks.
    public func modifierConsumed(controlCleared: Bool, altCleared: Bool) {
        if controlCleared { control.consumed() }
        if altCleared { alt.consumed() }
        sync()
    }

    private func sync() {
        #if os(iOS)
        guard let surface else { return }
        if surface.controlModifier != control.isArmed { surface.controlModifier = control.isArmed }
        if surface.metaModifier != alt.isArmed { surface.metaModifier = alt.isArmed }
        #endif
    }
}
