import SwiftUI
import TetherCore
import TetherUI

/// A window's panes (epic-remote-mac-client story 3): the `PaneLayout` tree drawn as nested splits with a draggable
/// 1 pt divider (the fraction is committed when the drag ends). When the window has more than one pane, the panes
/// without the focus are dimmed; the attention ring stays the pane's own orange one. Generic over the pane content,
/// so it depends on nothing but SwiftUI and TetherUI.
struct PaneTreeView<Leaf: View>: View {
    let node: PaneNode
    let focusedLeafID: UUID
    /// More than one pane in the window: the unfocused ones are dimmed.
    let dimsUnfocused: Bool
    /// A divider was let go at this fraction.
    let setFraction: (UUID, Double) -> Void
    @ViewBuilder let leaf: (PaneLeaf) -> Leaf

    var body: some View {
        switch node {
        case .leaf(let pane):
            leaf(pane)
                .overlay {
                    if dimsUnfocused, pane.id != focusedLeafID {
                        Color.black.opacity(0.22)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .split(let split):
            PaneSplitView(split: split, focusedLeafID: focusedLeafID, dimsUnfocused: dimsUnfocused,
                          setFraction: setFraction, leaf: leaf)
        }
    }
}

/// One split: its two children and the divider between them.
struct PaneSplitView<Leaf: View>: View {
    let split: PaneSplit
    let focusedLeafID: UUID
    let dimsUnfocused: Bool
    let setFraction: (UUID, Double) -> Void
    @ViewBuilder let leaf: (PaneLeaf) -> Leaf
    /// The divider's position while it is dragged.
    @State private var dragFraction: Double?

    private static var dividerThickness: CGFloat { 1 }

    var body: some View {
        GeometryReader { geometry in
            let horizontal = split.axis == .horizontal
            let total = max(0, (horizontal ? geometry.size.width : geometry.size.height) - Self.dividerThickness)
            let firstLength = (total * (dragFraction ?? split.fraction)).rounded()
            let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                child(split.first)
                    .frame(width: horizontal ? firstLength : nil, height: horizontal ? nil : firstLength)
                divider(horizontal: horizontal, total: total)
                child(split.second)
            }
            .coordinateSpace(.named(split.id))
        }
    }

    private func child(_ node: PaneNode) -> PaneTreeView<Leaf> {
        PaneTreeView(node: node, focusedLeafID: focusedLeafID, dimsUnfocused: dimsUnfocused,
                     setFraction: setFraction, leaf: leaf)
    }

    /// A hairline with a wider invisible grip; dragging it moves the split, letting go commits the fraction.
    private func divider(horizontal: Bool, total: CGFloat) -> some View {
        Rectangle()
            .fill(.separator)
            .frame(width: horizontal ? Self.dividerThickness : nil, height: horizontal ? nil : Self.dividerThickness)
            .overlay {
                Color.clear
                    .frame(width: horizontal ? 7 : nil, height: horizontal ? nil : 7)
                    .contentShape(Rectangle())
                    .pointerStyle(horizontal ? .columnResize : .rowResize)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named(split.id))
                            .onChanged { value in
                                guard total > 0 else { return }
                                let position = horizontal ? value.location.x : value.location.y
                                dragFraction = PaneLayout.clamp(Double(position / total))
                            }
                            .onEnded { _ in
                                if let dragFraction { setFraction(split.id, dragFraction) }
                                dragFraction = nil
                            }
                    )
            }
            .accessibilityHidden(true)
    }
}

/// An empty pane: the sessions of every host to pick from (a session shown in another pane is marked, and picking it
/// focuses that pane). The host's connection is a symbol plus its label, never colour alone.
struct EmptyPanePicker: View {
    let groups: [HostSidebar.Group]
    /// Sessions shown in another pane.
    let shown: Set<SessionRoute>
    let pick: (SessionRoute) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Open a session in this pane", systemImage: "rectangle.split.2x1")
                .font(.title3)
            if groups.allSatisfy(\.tabs.isEmpty) {
                Text("No sessions yet. Start one with New Session (⌘T).")
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(verbatim: group.name)
                                    .font(.headline)
                                Text(group.dot.label)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(group.tabs) { tab in
                                Button {
                                    pick(tab.route)
                                } label: {
                                    HStack(spacing: 8) {
                                        StatusBadge(status: tab.status, showsLabel: false)
                                        Text(verbatim: tab.title)
                                            .lineLimit(1)
                                        if let folder = tab.folder {
                                            Text(verbatim: folder)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer(minLength: 4)
                                        if shown.contains(tab.route) {
                                            Text("In another pane")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .padding(.vertical, 3)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20)
        .frame(maxWidth: 560, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}

/// A pane restored with a session its host has not listed yet: "Connecting to {host}…".
struct PaneWaitingView: View {
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(verbatim: text)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
