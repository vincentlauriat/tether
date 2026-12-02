import SwiftUI
import TetherCore
import TetherUI

/// A pending approval in the cockpit's Inbox (sidebar): the orange leading rule, tool and summary, session and age.
/// The decision is never made from the row: selecting it shows the full card in the detail.
struct ApprovalInboxRow: View {
    let model: ApprovalCardModel

    var body: some View {
        let request = model.card.request
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(SessionStatus.Tone.approval.color)
                .frame(width: 4)
            Image(systemName: "hand.raised.fill")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(SessionStatus.Tone.approval.color)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "\(request.tool): \(request.summary)").font(.headline).lineLimit(1)
                Text(verbatim: "\(model.card.agentName) · \(request.sessionName ?? "Session")")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(Date(timeIntervalSince1970: TimeInterval(request.createdAt) / 1000), style: .relative)
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(model.card.agentName) needs approval, \(request.tool), "
                                 + "\(request.sessionName ?? "session")"))
    }
}

/// An answered, expired or cancelled approval of the last 24 h (greyed), with who answered on which device.
struct ApprovalHistoryRow: View {
    let record: ApprovalRecord
    let session: String

    var body: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 4)
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "\(record.tool ?? "Tool") · \(session)").lineLimit(1)
                Text(record.statusText(time: Self.time)).font(.caption).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    static let time: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }

    private var symbol: String {
        switch record.outcome {
        case .approved?: "checkmark.circle"
        case .denied?: "xmark.circle"
        case .expired?: "clock"
        default: "minus.circle"
        }
    }
}

/// The detail of a history row whose request this Mac never saw (it only knows the host's events: no summary or
/// input, which never enter events).
struct ApprovalHistoryDetail: View {
    let record: ApprovalRecord
    let session: String

    var body: some View {
        Form {
            Section {
                LabeledContent("Tool", value: record.tool ?? "—")
                LabeledContent("Session", value: session)
                if let raised = record.raisedAt {
                    LabeledContent("Raised", value: raised.formatted(date: .abbreviated, time: .shortened))
                }
                LabeledContent("Result", value: record.statusText(time: ApprovalHistoryRow.time))
            } header: {
                Text("Approval").font(.title3)
            } footer: {
                Text("The request itself was shown only on the devices that were connected when it was raised.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .foregroundStyle(.secondary)
    }
}

/// The Inbox count (DESIGN.md `inbox-badge`): orange capsule, pending approvals only.
struct InboxBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text("\(count)")
                .font(.caption.weight(.semibold)).monospacedDigit()
                .foregroundStyle(SessionStatus.Tone.approval.onColor)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(SessionStatus.Tone.approval.color, in: Capsule())
                .accessibilityLabel("\(count) pending")
        }
    }
}

extension SessionStatus.Tone {
    /// `on-status-approval`: text on the orange badge.
    var onColor: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(rgb: 0x000000) : NSColor(rgb: 0xFFFFFF)
        })
    }
}
