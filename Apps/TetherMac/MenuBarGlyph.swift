import AppKit
import TetherUI

/// The tether menu bar glyph (DESIGN.md `menu-bar-glyph`): two small nodes joined by a curved line, drawn as an
/// 18 pt template image. Variants: normal, attention (filled dot) and not running (slashed).
enum MenuBarGlyph {
    static func image(_ variant: MenuBarGlyphVariant) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let left = NSRect(x: 1.5, y: 2.5, width: 5, height: 5)
            let right = NSRect(x: 11.5, y: 10.5, width: 5, height: 5)
            NSBezierPath(ovalIn: left).fill()
            NSBezierPath(ovalIn: right).fill()
            let line = NSBezierPath()
            line.lineWidth = 1.6
            line.lineCapStyle = .round
            line.move(to: NSPoint(x: left.midX, y: left.midY))
            line.curve(to: NSPoint(x: right.midX, y: right.midY),
                       controlPoint1: NSPoint(x: 9, y: 2), controlPoint2: NSPoint(x: 9, y: 16))
            line.stroke()
            switch variant {
            case .normal:
                break
            case .attention:
                NSBezierPath(ovalIn: NSRect(x: 12, y: 1, width: 5, height: 5)).fill()
            case .notRunning:
                let slash = NSBezierPath()
                slash.lineWidth = 1.8
                slash.lineCapStyle = .round
                slash.move(to: NSPoint(x: 2, y: 16))
                slash.line(to: NSPoint(x: 16, y: 2))
                slash.stroke()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = switch variant {
        case .normal: "Tether"
        case .attention: "Tether, needs you"
        case .notRunning: "Tether, host not running"
        }
        return image
    }
}
