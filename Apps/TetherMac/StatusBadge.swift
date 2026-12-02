import AppKit
import SwiftUI
import TetherUI

/// The status badge (DESIGN.md `status-badge-*`): an SF Symbol tinted with its status colour plus the label. A change
/// animates once (replace + one bounce); only Running loops (the variable-colour waveform). Reduce Motion turns the
/// change into a cross-fade and makes the waveform static.
struct StatusBadge: View {
    let status: SessionStatus
    var showsLabel = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            if let symbol = status.symbol {
                Image(systemName: symbol)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(status.tone.color)
                    .symbolEffect(.variableColor.iterative, options: .repeating,
                                  isActive: status == .running && !reduceMotion)
                    .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? nil : status)
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                    .frame(width: 18)
            } else {
                ProgressView().controlSize(.small).frame(width: 18)
            }
            if showsLabel {
                Text(status.label).font(.caption)
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .default, value: status)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.label)
    }
}

extension SessionStatus.Tone {
    /// The DESIGN.md token, light or `-dark` by the view's appearance.
    var color: Color { Color(nsColor: nsColor) }

    var nsColor: NSColor {
        let token = token
        return NSColor(name: NSColor.Name(token.name)) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(rgb: dark ? token.dark : token.light)
        }
    }
}

extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}
