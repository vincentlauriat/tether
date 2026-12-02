import Foundation

/// Text the owner asked to paste (EXPERIENCE.md, clipboard and input): more than `confirmationLines` lines are
/// confirmed first, with a preview, because a multi-line paste into a shell runs each line as a command.
public struct PasteText: Equatable, Sendable {
    /// Pasting more lines than this asks first.
    public static let confirmationLines = 5
    /// Lines the confirmation shows.
    public static let previewLines = 8

    public let text: String

    public init(_ text: String) {
        self.text = text
    }

    /// Lines as the shell sees them: a trailing line break does not open an extra line.
    public var lineCount: Int {
        let lines = Self.lines(of: text)
        return lines.last == "" ? lines.count - 1 : lines.count
    }

    public var needsConfirmation: Bool { lineCount > Self.confirmationLines }

    /// The first `previewLines` lines, for the confirmation.
    public var preview: String {
        Self.lines(of: text).prefix(Self.previewLines).joined(separator: "\n")
    }

    /// Lines past the preview ("…and 4 more lines").
    public var linesBeyondPreview: Int { max(0, lineCount - Self.previewLines) }

    /// The text as the PTY gets it: every line break (LF, CRLF) becomes CR, what Return sends. The surface then
    /// wraps it in bracketed paste when the program enabled mode 2004, and blanks control bytes such as ESC, so
    /// pasted text can never close the bracket early.
    public var normalized: String {
        text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
    }

    private static func lines(of text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
}

/// A two-finger swipe as arrow keys (EXPERIENCE.md, terminal interaction): one key per `step` points of travel,
/// along the axis the swipe started on. A pinch uses the same two fingers: once the fingers spread or close by more
/// than `pinchTolerance`, the gesture is a pinch and sends nothing more.
public struct TwoFingerSwipe: Sendable, Equatable {
    public static let step: Double = 24
    /// Travel before the axis is chosen.
    public static let axisSlop: Double = 8
    /// A scale this far from 1 makes the gesture a pinch.
    public static let pinchTolerance: Double = 0.08

    public enum Axis: Sendable, Equatable { case horizontal, vertical }

    public private(set) var axis: Axis?
    /// The gesture turned out to be a pinch: no more keys.
    public private(set) var isPinch = false
    private var sent = 0

    public init() {}

    /// The fingers' total travel since the gesture began (points; y grows downward) and the pinch scale (1 = none).
    /// Returns the keys to send now.
    public mutating func update(dx: Double, dy: Double, scale: Double = 1) -> [TerminalKey] {
        if abs(scale - 1) > Self.pinchTolerance { isPinch = true }
        guard !isPinch else { return [] }
        if axis == nil {
            guard max(abs(dx), abs(dy)) >= Self.axisSlop else { return [] }
            axis = abs(dx) >= abs(dy) ? .horizontal : .vertical
        }
        let travel = axis == .horizontal ? dx : dy
        let steps = Int((travel / Self.step).rounded(.towardZero))
        let delta = steps - sent
        guard delta != 0 else { return [] }
        sent = steps
        let key: TerminalKey = switch (axis, delta > 0) {
        case (.horizontal, true): .right
        case (.horizontal, false): .left
        case (_, true): .down
        case (_, false): .up
        }
        return Array(repeating: key, count: abs(delta))
    }

    /// Keys were sent: a pinch that starts later in the same gesture is no longer a pinch.
    public var hasSentKeys: Bool { sent != 0 }
}

extension TerminalFontSize {
    /// The size a pinch ends on: the starting size times the pinch scale, to the half point, within the range.
    public static func pinched(from size: Double, scale: Double) -> Double {
        guard scale.isFinite, scale > 0 else { return clamped(size) }
        return clamped((size * scale * 2).rounded() / 2)
    }
}

/// The terminal font size the owner chose on this device (DESIGN.md: user-set, independent of Dynamic Type).
/// Kept in the app's own defaults, which are not synced between devices.
public struct TerminalFontPreference: Sendable {
    public static let key = "terminal.fontSize"
    private let defaultSize: Double
    private let suite: String?

    /// `suite` names a separate defaults domain (tests); `nil` is the app's standard defaults.
    public init(defaultSize: Double = TerminalFontSize.phoneDefault, suite: String? = nil) {
        self.defaultSize = defaultSize
        self.suite = suite
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public var size: Double {
        let stored = defaults.double(forKey: Self.key)
        return stored > 0 ? TerminalFontSize.clamped(stored) : defaultSize
    }

    public func save(_ size: Double) {
        defaults.set(TerminalFontSize.clamped(size), forKey: Self.key)
    }
}

/// Settings → Terminal → Option as Meta (EXPERIENCE.md, hardware keyboard): on by default, kept on this device.
public struct TerminalOptionAsMetaPreference: Sendable {
    public static let key = "terminal.optionAsMeta"
    private let suite: String?

    /// `suite` names a separate defaults domain (tests); `nil` is the app's standard defaults.
    public init(suite: String? = nil) {
        self.suite = suite
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public var isOn: Bool {
        get { defaults.object(forKey: Self.key) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.key) }
    }
}
