/// An sRGB colour of a terminal palette, 8 bits per channel.
public struct TerminalRGB: Sendable, Equatable {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// `#RRGGBB` as written in DESIGN.md.
    public init(_ hex: StaticString) {
        let text = hex.description.drop { $0 == "#" }
        let value = UInt32(text, radix: 16) ?? 0
        self.init(red: UInt8((value >> 16) & 0xFF), green: UInt8((value >> 8) & 0xFF), blue: UInt8(value & 0xFF))
    }
}

/// A terminal palette (DESIGN.md, Colors: `term-day-*`, `term-night-*`). v1 ships exactly these two.
public struct TerminalTheme: Sendable, Equatable {
    public var name: String
    public var background: TerminalRGB
    public var foreground: TerminalRGB
    public var cursor: TerminalRGB
    public var selection: TerminalRGB
    /// The 16 ANSI slots, 0–15.
    public var ansi: [TerminalRGB]

    /// Tether Day, for the light appearance.
    public static let day = TerminalTheme(
        name: "Tether Day",
        background: TerminalRGB("#FBFBF8"), foreground: TerminalRGB("#1F2328"),
        cursor: TerminalRGB("#0B6F68"), selection: TerminalRGB("#CDE9E6"),
        ansi: [TerminalRGB("#1F2328"), TerminalRGB("#C4251D"), TerminalRGB("#1A7F37"), TerminalRGB("#8A6100"),
               TerminalRGB("#0757C9"), TerminalRGB("#8E3FC9"), TerminalRGB("#0B7A73"), TerminalRGB("#646C75"),
               TerminalRGB("#57606A"), TerminalRGB("#A4120B"), TerminalRGB("#116329"), TerminalRGB("#6E4C00"),
               TerminalRGB("#0A3F9E"), TerminalRGB("#6E2CA6"), TerminalRGB("#075E58"), TerminalRGB("#5C646D")])

    /// Tether Night, for the dark appearance.
    public static let night = TerminalTheme(
        name: "Tether Night",
        background: TerminalRGB("#0F1215"), foreground: TerminalRGB("#D8DEE4"),
        cursor: TerminalRGB("#3CCFC2"), selection: TerminalRGB("#2A3A40"),
        ansi: [TerminalRGB("#1B2026"), TerminalRGB("#FF6B6B"), TerminalRGB("#5FD38D"), TerminalRGB("#E8C468"),
               TerminalRGB("#6CB6FF"), TerminalRGB("#D59CFF"), TerminalRGB("#4FD1C5"), TerminalRGB("#C9D1D9"),
               TerminalRGB("#7D8590"), TerminalRGB("#FF8E8E"), TerminalRGB("#85E6A8"), TerminalRGB("#F5D88A"),
               TerminalRGB("#96CBFF"), TerminalRGB("#E3B8FF"), TerminalRGB("#7FE3D8"), TerminalRGB("#F0F3F6")])

    /// The terminal follows the system appearance (DESIGN.md, Terminal palettes).
    public static func forAppearance(dark: Bool) -> TerminalTheme {
        dark ? .night : .day
    }
}

/// The terminal grid's font size (DESIGN.md, typography `terminal`): SF Mono, user-set 9–28 pt, 13 pt on the Mac.
/// It does not follow Dynamic Type.
public enum TerminalFontSize {
    public static let range: ClosedRange<Double> = 9...28
    public static let macDefault: Double = 13
    /// iPhone and iPad: 80 columns of 12 pt SF Mono do not fit a phone; the owner pinches to change it (story 2.4).
    public static let phoneDefault: Double = 12

    public static func clamped(_ size: Double) -> Double {
        min(max(size, range.lowerBound), range.upperBound)
    }

    /// ⌘+
    public static func bigger(_ size: Double) -> Double { clamped(size.rounded() + 1) }

    /// ⌘−
    public static func smaller(_ size: Double) -> Double { clamped(size.rounded() - 1) }
}
