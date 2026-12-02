import SwiftUI

/// The status badge (DESIGN.md `status-badge-*`), shared by the Mac and iOS cockpits: an SF Symbol tinted with its
/// status colour plus the label. A change animates once (replace + one bounce); only Running loops (the variable-colour
/// waveform). Reduce Motion turns the change into a cross-fade and makes the waveform static.
public struct StatusBadge: View {
    let status: SessionStatus
    var showsLabel: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(status: SessionStatus, showsLabel: Bool = true) {
        self.status = status
        self.showsLabel = showsLabel
    }

    public var body: some View {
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
    public var color: Color { token.color }
}
