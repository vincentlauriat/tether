import Foundation

/// Terminal output as plain text lines, for VoiceOver (EXPERIENCE.md#accessibility-floor): escape sequences (CSI,
/// OSC, DCS, charset selections) are dropped, a carriage return that is not part of a line break starts the line
/// over (progress bars, prompts redrawn in place), backspace removes the previous character, other controls are
/// ignored, and trailing blanks are trimmed. The text is only ever spoken, never stored or logged.
public enum TerminalPlainText {
    public static func lines(_ bytes: some Collection<UInt8>) -> [String] {
        var lines: [String] = []
        var line: [UInt8] = []
        var state = State.text
        var pendingReturn = false

        func endLine() {
            lines.append(trimmed(line))
            line = []
        }

        for byte in bytes {
            switch state {
            case .text:
                switch byte {
                case 0x1B: state = .escape
                case 0x0A:
                    endLine()
                    pendingReturn = false
                case 0x0D: pendingReturn = true
                case 0x08:
                    // Drop the last character (a whole UTF-8 sequence).
                    while let last = line.popLast(), last & 0xC0 == 0x80 {}
                case 0x00..<0x20, 0x7F: break
                default:
                    if pendingReturn {
                        line = []
                        pendingReturn = false
                    }
                    line.append(byte)
                }
            case .escape:
                switch byte {
                case UInt8(ascii: "["): state = .csi
                case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "X"), UInt8(ascii: "^"), UInt8(ascii: "_"):
                    state = .string
                case 0x20...0x2F: state = .escapeIntermediate
                default: state = .text
                }
            case .escapeIntermediate:
                if !(0x20...0x2F).contains(byte) { state = .text }
            case .csi:
                if (0x40...0x7E).contains(byte) { state = .text }
            case .string:
                if byte == 0x07 { state = .text } else if byte == 0x1B { state = .stringEscape }
            case .stringEscape:
                state = byte == UInt8(ascii: "\\") ? .text : .string
            }
        }
        if !line.isEmpty { endLine() }
        while lines.last == "" { lines.removeLast() }
        return lines
    }

    private enum State { case text, escape, escapeIntermediate, csi, string, stringEscape }

    private static func trimmed(_ bytes: [UInt8]) -> String {
        var text = String(decoding: bytes, as: UTF8.self)
        while text.last?.isWhitespace == true { text.removeLast() }
        return text
    }
}

/// The output since the owner's last input, for "Read new output": at most `limit` bytes are kept (the newest), and
/// the announcement reads the last `maxLines` lines with a count of what was skipped.
public struct TerminalOutputLog: Sendable {
    public static let maxLines = 40
    public static let limit = 256 * 1024

    private var bytes: [UInt8] = []
    /// Bytes were dropped from the front since the last input.
    private var truncated = false

    public init() {}

    public mutating func append(_ data: some Collection<UInt8>) {
        bytes.append(contentsOf: data)
        if bytes.count > Self.limit {
            bytes.removeFirst(bytes.count - Self.limit)
            truncated = true
        }
    }

    /// The owner typed: what follows is new output.
    public mutating func reset() {
        bytes = []
        truncated = false
    }

    public var announcement: String {
        let lines = TerminalPlainText.lines(bytes)
        guard !lines.isEmpty else { return "No new output." }
        let kept = lines.suffix(Self.maxLines)
        let skipped = lines.count - kept.count
        let text = kept.joined(separator: "\n")
        if truncated { return "Earlier lines skipped.\n\(text)" }
        if skipped > 0 { return "\(skipped) earlier \(skipped == 1 ? "line" : "lines") skipped.\n\(text)" }
        return text
    }
}

/// The line the owner is typing, for the summary's "last command": printable input up to Return, with backspace;
/// escape sequences (arrows, terminal answers) are ignored. Kept in memory only.
public struct TypedLine: Sendable {
    private var line: [UInt8] = []
    private var inEscape = false
    private var inCSI = false
    private var inSS3 = false

    public init() {}

    /// Feeds typed bytes; returns each line submitted with Return.
    public mutating func consume(_ bytes: some Collection<UInt8>) -> [String] {
        var submitted: [String] = []
        for byte in bytes {
            if inCSI {
                if (0x40...0x7E).contains(byte) { inCSI = false }
                continue
            }
            if inSS3 {
                inSS3 = false
                continue
            }
            if inEscape {
                inEscape = false
                inCSI = byte == UInt8(ascii: "[")
                inSS3 = byte == UInt8(ascii: "O")
                continue
            }
            switch byte {
            case 0x1B: inEscape = true
            case 0x0D, 0x0A:
                let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { submitted.append(text) }
                line = []
            case 0x7F, 0x08:
                while let last = line.popLast(), last & 0xC0 == 0x80 {}
            case 0x03, 0x15: line = [] // ^C, ^U
            case 0x00..<0x20: break
            default: line.append(byte)
            }
        }
        return submitted
    }
}
