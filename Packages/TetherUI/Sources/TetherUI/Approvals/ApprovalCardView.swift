import SwiftUI
import TetherCore
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// The shared approval card (DESIGN.md `approval-card`, `button-approve`, `button-deny`; EXPERIENCE.md "Approval states"
/// and "Accessibility floor"), rendering an `ApprovalCardModel`. Placed by the Mac cockpit and menu bar
/// (epic-multi-agent-cockpit story 2) and, later, by the iOS Inbox and approval detail.
///
/// INV-7, no blind approval: the header names the agent, session and host, and the exact request (`tool_input`) is
/// shown whole, inert (`Text(verbatim:)`: no links, no data detection), scrolling inside the card when long. Deny and
/// Approve are the same size, Deny leading and never red, neither the default action; the card shows "Approved" only
/// once the host confirmed it, and stays in place with the result instead of vanishing.
public struct ApprovalCardView: View {
    /// What inside the card has keyboard focus.
    enum FocusTarget: Hashable {
        case card, deny, approve
    }

    private let model: ApprovalCardModel
    private let keyboardShortcuts: Bool
    private let focusOnAppear: Bool
    private let requestMaxHeight: CGFloat
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var focus: FocusTarget?

    /// - Parameters:
    ///   - keyboardShortcuts: ⌘⏎ approves and ⌘⌫ denies **while this card has focus** (the card or one of its
    ///     buttons; EXPERIENCE.md, Decision buttons). Several cards on one surface never share the shortcuts: only the
    ///     focused one answers, so a shortcut never decides a request the owner is not looking at. Return alone does
    ///     nothing (no default action).
    ///   - focusOnAppear: takes focus when shown (the cockpit's selected approval).
    ///   - requestMaxHeight: the request scrolls inside the card above this height (the menu bar panel passes less).
    public init(model: ApprovalCardModel, keyboardShortcuts: Bool = false, focusOnAppear: Bool = false,
                requestMaxHeight: CGFloat = 320) {
        self.model = model
        self.keyboardShortcuts = keyboardShortcuts
        self.focusOnAppear = focusOnAppear
        self.requestMaxHeight = requestMaxHeight
    }

    /// Whether ⌘⏎ / ⌘⌫ act on this card now.
    private var shortcutsEnabled: Bool { keyboardShortcuts && focus != nil && card.buttons.visible }

    private var card: ApprovalCard { model.card }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            request
            metadata
            if let status = model.statusText() {
                Text(status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            if card.buttons.visible {
                buttons
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .opacity(card.isOpen ? 1 : 0.75)
        .focusable(keyboardShortcuts)
        .focused($focus, equals: .card)
        .onAppear {
            if focusOnAppear, keyboardShortcuts { focus = .card }
        }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "hand.raised.fill")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(card.isOpen ? SessionStatus.ColorToken.statusApproval.color : .secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: card.isOpen ? "\(card.agentName) needs approval" : "\(card.agentName) asked for approval")
                    .font(.headline)
                Text(verbatim: "\(card.request.sessionName ?? "Session") on \(card.hostName)")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    /// Tool, summary and the exact input, never truncated (EXPERIENCE.md: the full request is always visible).
    private var request: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: "\(card.request.tool): \(card.request.summary)")
                .font(.system(.callout, design: .monospaced).weight(.semibold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if !card.toolInputText.isEmpty {
                ScrollView {
                    Text(verbatim: card.toolInputText)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxHeight: requestMaxHeight)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityLabel(Text(verbatim: card.toolInputText))
            }
        }
    }

    private var metadata: some View {
        HStack(spacing: 6) {
            if let cwd = card.request.cwd {
                Text(verbatim: cwd)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 4)
            Text(Date(timeIntervalSince1970: TimeInterval(card.request.createdAt) / 1000), style: .relative)
                .font(.caption).monospacedDigit()
        }
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private var buttons: some View {
        let layout = ApprovalCard.stacksButtons(accessibilitySize: typeSize.isAccessibilitySize)
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        VStack(alignment: .leading, spacing: 8) {
            layout {
                ForEach(ApprovalCard.buttonOrder, id: \.rawValue) { decision in
                    decisionButton(decision)
                }
            }
            if card.buttons.retry {
                Button("Retry") { Task { await model.retry() } }
            }
        }
    }

    @ViewBuilder private func decisionButton(_ decision: ApprovalDecision) -> some View {
        let buttons = card.buttons
        let enabled = decision == .approve ? buttons.approveEnabled : buttons.denyEnabled
        let button = Button {
            Task { await model.tap(decision) }
        } label: {
            ZStack {
                Text(ApprovalCard.buttonName(decision)).opacity(buttons.busy == decision ? 0 : 1)
                if buttons.busy == decision {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(!enabled)
        .focused($focus, equals: decision == .approve ? .approve : .deny)
        .accessibilityLabel(ApprovalCard.buttonName(decision))
        .help(shortcutsEnabled ? (decision == .approve ? "Approve (⌘⏎)" : "Deny (⌘⌫)") : "")
        if decision == .approve {
            button
                .buttonStyle(.borderedProminent)
                .tint(SessionStatus.ColorToken.accent.color)
                .approvalShortcut(.return, enabled: shortcutsEnabled)
        } else {
            // Neutral ink, never red: Deny is a normal decision (DESIGN.md).
            button
                .buttonStyle(.bordered)
                .approvalShortcut(.delete, enabled: shortcutsEnabled)
        }
    }
}

private extension View {
    /// ⌘ + `key`, only on the focused card. Return alone never answers: no `.defaultAction`.
    @ViewBuilder func approvalShortcut(_ key: KeyEquivalent, enabled: Bool) -> some View {
        if enabled {
            keyboardShortcut(key, modifiers: .command)
        } else {
            self
        }
    }
}

public extension SessionStatus.ColorToken {
    /// `accent` ("Tether teal"): the primary action, Approve.
    static let accent = SessionStatus.ColorToken(name: "accent", light: 0x0B6F68, dark: 0x3CCFC2)
    /// `status-approval`: the one attention colour.
    static let statusApproval = SessionStatus.Tone.approval.token
    /// `on-status-approval`: text on the orange `inbox-badge`.
    static let onStatusApproval = SessionStatus.ColorToken(name: "on-status-approval", light: 0xFFFFFF, dark: 0x000000)

    /// The light value, or the `-dark` one in a dark appearance.
    var color: Color {
        let token = self
        #if canImport(AppKit)
        return Color(nsColor: NSColor(name: NSColor.Name(token.name)) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return Self.platformColor(dark ? token.dark : token.light)
        })
        #else
        return Color(uiColor: UIColor { traits in
            Self.platformColor(traits.userInterfaceStyle == .dark ? token.dark : token.light)
        })
        #endif
    }

    #if canImport(AppKit)
    private static func platformColor(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
    #else
    private static func platformColor(_ rgb: UInt32) -> UIColor {
        UIColor(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
    #endif
}
