import SwiftUI

/// The glass capsule of a non-normal connection state (DESIGN.md `connection-capsule`): a symbol (or a spinner), a
/// short label, an optional detail line and one action. Shared by the iPhone/iPad app and Tether Remote.
public struct ConnectionCapsule: View {
    let text: String
    var symbol: String?
    /// No spinner (a settled state such as "Resumed…").
    var plain = false
    /// "3 keys queued", under the text.
    var detail: String?
    /// One action in the capsule (Cancel for the queue, Retry for an offline host).
    var action: (title: String, run: () -> Void)?

    public init(text: String, symbol: String? = nil, plain: Bool = false, detail: String? = nil,
                action: (title: String, run: () -> Void)? = nil) {
        self.text = text
        self.symbol = symbol
        self.plain = plain
        self.detail = detail
        self.action = action
    }

    public var body: some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol)
            } else if !plain {
                ProgressView().controlSize(.mini)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(text).font(.caption).lineLimit(2)
                if let detail {
                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let action {
                Button(action.title, action: action.run)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
        .textCase(nil)
        .accessibilityElement(children: .combine)
    }
}
