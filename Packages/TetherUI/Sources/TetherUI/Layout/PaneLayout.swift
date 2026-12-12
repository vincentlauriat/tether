import CoreGraphics
import Foundation
import TetherCore

// Tether Remote's panes and windows (epic-remote-mac-client story 3): a pure, Codable model the app drives and
// persists. Each window holds a tree of panes (split right / split down, a fraction per split); each pane shows at
// most one session, and a session is shown in at most one pane across every window (the host link keeps one terminal
// per session id). Closing a pane or a window only forgets the layout: the session keeps running on its host.
// Foundation only, so `swift test` covers it; no iOS caller.

/// The session a pane shows: its host and id only. The record (title, status) is read from the host link at display
/// time, so a pane restored from the file shows the current state, or waits while its host is not live.
public struct PaneSessionKey: Codable, Hashable, Sendable {
    public var hostID: String
    public var sessionID: WireID

    public init(hostID: String, sessionID: WireID) {
        self.hostID = hostID
        self.sessionID = sessionID
    }
}

/// How a split lays out its two children.
public enum PaneAxis: String, Codable, Sendable {
    /// Side by side: `first` on the left, `second` on the right (Split Right, ⌘D).
    case horizontal
    /// Stacked: `first` above, `second` below (Split Down, ⌘⇧D).
    case vertical
}

/// A focus move (⌘⌥ arrows).
public enum PaneDirection: Sendable, CaseIterable {
    case left, right, up, down
}

/// One pane: empty (the picker) or one session.
public struct PaneLeaf: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var session: PaneSessionKey?

    public init(id: UUID = UUID(), session: PaneSessionKey? = nil) {
        self.id = id
        self.session = session
    }
}

/// Two children and where the divider sits (`fraction` of the split's width or height given to `first`).
public struct PaneSplit: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var axis: PaneAxis
    public var fraction: Double
    public var first: PaneNode
    public var second: PaneNode

    public init(id: UUID = UUID(), axis: PaneAxis, fraction: Double = 0.5, first: PaneNode, second: PaneNode) {
        self.id = id
        self.axis = axis
        self.fraction = fraction
        self.first = first
        self.second = second
    }
}

public indirect enum PaneNode: Codable, Equatable, Sendable {
    case leaf(PaneLeaf)
    case split(PaneSplit)

    /// The leaves in reading order (left to right, top to bottom within each split).
    public var leaves: [PaneLeaf] {
        switch self {
        case .leaf(let leaf): [leaf]
        case .split(let split): split.first.leaves + split.second.leaves
        }
    }

    var id: UUID {
        switch self {
        case .leaf(let leaf): leaf.id
        case .split(let split): split.id
        }
    }
}

/// One window's panes and which one has the focus (it takes the keys, and the sidebar's selection is its session).
public struct PaneLayout: Codable, Equatable, Sendable {
    /// A divider never squeezes a pane below 15 % of its split.
    public static let minFraction = 0.15
    public static let maxFraction = 0.85
    public static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    public private(set) var root: PaneNode
    public private(set) var focusedLeafID: UUID

    /// One pane, focused, showing `session` (or the picker).
    public init(session: PaneSessionKey? = nil) {
        let leaf = PaneLeaf(session: session)
        root = .leaf(leaf)
        focusedLeafID = leaf.id
    }

    public var leaves: [PaneLeaf] { root.leaves }

    public var focusedLeaf: PaneLeaf {
        leaf(focusedLeafID) ?? leaves[0]
    }

    public func leaf(_ id: UUID) -> PaneLeaf? {
        leaves.first { $0.id == id }
    }

    public func leaf(showing key: PaneSessionKey) -> PaneLeaf? {
        leaves.first { $0.session == key }
    }

    public func splitNode(_ id: UUID) -> PaneSplit? {
        func find(_ node: PaneNode) -> PaneSplit? {
            guard case .split(let split) = node else { return nil }
            if split.id == id { return split }
            return find(split.first) ?? find(split.second)
        }
        return find(root)
    }

    /// Splits `id` (the focused pane by default): the pane keeps its session on the left / top, a new empty pane
    /// appears on the right / below and takes the focus. Returns the new pane's id.
    @discardableResult
    public mutating func split(_ axis: PaneAxis, leaf id: UUID? = nil) -> UUID {
        let target = id.flatMap { leaf($0) }?.id ?? focusedLeafID
        let added = PaneLeaf()
        root = Self.map(root) { node in
            guard case .leaf(let leaf) = node, leaf.id == target else { return nil }
            return .split(PaneSplit(axis: axis, first: .leaf(leaf), second: .leaf(added)))
        }
        focusedLeafID = added.id
        return added.id
    }

    public enum CloseResult: Equatable, Sendable {
        /// The pane is gone; its sibling took the space.
        case closed
        /// It was the window's only pane: it is cleared, and the window should close.
        case lastPane
        case notFound
    }

    /// Closes the pane `id`. Its sibling takes the whole split; if it had the focus, the neighbour that took its
    /// place gets it. The window's only pane is cleared instead (`.lastPane`).
    @discardableResult
    public mutating func close(_ id: UUID) -> CloseResult {
        guard leaf(id) != nil else { return .notFound }
        if case .leaf = root {
            show(nil, in: id)
            return .lastPane
        }
        var heir: UUID?
        root = Self.map(root) { node in
            guard case .split(let split) = node else { return nil }
            if case .leaf(let leaf) = split.first, leaf.id == id {
                heir = split.second.leaves.first?.id
                return split.second
            }
            if case .leaf(let leaf) = split.second, leaf.id == id {
                heir = split.first.leaves.last?.id
                return split.first
            }
            return nil
        }
        if focusedLeafID == id, let heir { focusedLeafID = heir }
        return .closed
    }

    /// Shows `key` in the pane `id` (`nil`: the picker). Uniqueness across panes is `PaneWorkspace.place`'s job.
    public mutating func show(_ key: PaneSessionKey?, in id: UUID) {
        root = Self.map(root) { node in
            guard case .leaf(var leaf) = node, leaf.id == id else { return nil }
            leaf.session = key
            return .leaf(leaf)
        }
    }

    @discardableResult
    public mutating func focus(_ id: UUID) -> Bool {
        guard leaf(id) != nil else { return false }
        focusedLeafID = id
        return true
    }

    /// Moves the focus to the nearest pane in `direction` that faces the focused one (overlaps it across the move).
    /// Nearest edge first, then the most overlap, then reading order. Nothing there: no change.
    @discardableResult
    public mutating func moveFocus(_ direction: PaneDirection) -> Bool {
        let frames = frames()
        guard let from = frames[focusedLeafID] else { return false }
        let epsilon = 1e-9
        var best: (id: UUID, distance: Double, overlap: Double)?
        for leaf in leaves where leaf.id != focusedLeafID {
            guard let to = frames[leaf.id] else { continue }
            let distance: Double, overlap: Double
            switch direction {
            case .right:
                guard to.minX >= from.maxX - epsilon else { continue }
                distance = to.minX - from.maxX
                overlap = min(from.maxY, to.maxY) - max(from.minY, to.minY)
            case .left:
                guard to.maxX <= from.minX + epsilon else { continue }
                distance = from.minX - to.maxX
                overlap = min(from.maxY, to.maxY) - max(from.minY, to.minY)
            case .down:
                guard to.minY >= from.maxY - epsilon else { continue }
                distance = to.minY - from.maxY
                overlap = min(from.maxX, to.maxX) - max(from.minX, to.minX)
            case .up:
                guard to.maxY <= from.minY + epsilon else { continue }
                distance = from.minY - to.maxY
                overlap = min(from.maxX, to.maxX) - max(from.minX, to.minX)
            }
            guard overlap > epsilon else { continue }
            if let current = best {
                let closer = distance < current.distance - epsilon
                let sameDistance = abs(distance - current.distance) <= epsilon
                guard closer || (sameDistance && overlap > current.overlap + epsilon) else { continue }
            }
            best = (leaf.id, distance, overlap)
        }
        guard let best else { return false }
        focusedLeafID = best.id
        return true
    }

    /// Each pane's frame within `bounds`, origin top-left (below = larger y). The view draws dividers between them.
    public func frames(in bounds: CGRect = PaneLayout.unit) -> [UUID: CGRect] {
        var result: [UUID: CGRect] = [:]
        func lay(_ node: PaneNode, _ rect: CGRect) {
            switch node {
            case .leaf(let leaf):
                result[leaf.id] = rect
            case .split(let split):
                let (first, second) = Self.divide(rect, axis: split.axis, fraction: split.fraction)
                lay(split.first, first)
                lay(split.second, second)
            }
        }
        lay(root, bounds)
        return result
    }

    /// The two halves of `rect` for a split.
    public static func divide(_ rect: CGRect, axis: PaneAxis, fraction: Double) -> (CGRect, CGRect) {
        switch axis {
        case .horizontal:
            let width = rect.width * fraction
            return (CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height),
                    CGRect(x: rect.minX + width, y: rect.minY, width: rect.width - width, height: rect.height))
        case .vertical:
            let height = rect.height * fraction
            return (CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height),
                    CGRect(x: rect.minX, y: rect.minY + height, width: rect.width, height: rect.height - height))
        }
    }

    public static func clamp(_ fraction: Double) -> Double {
        guard fraction.isFinite else { return 0.5 }
        return min(max(fraction, minFraction), maxFraction)
    }

    /// Moves the divider of split `id` (clamped to 0.15–0.85).
    public mutating func setFraction(_ fraction: Double, split id: UUID) {
        root = Self.map(root) { node in
            guard case .split(var split) = node, split.id == id else { return nil }
            split.fraction = Self.clamp(fraction)
            return .split(split)
        }
    }

    /// Clears every pane whose session `isGone` (the pane stays, on the picker). Returns the cleared keys.
    @discardableResult
    public mutating func clear(_ isGone: (PaneSessionKey) -> Bool) -> [PaneSessionKey] {
        var cleared: [PaneSessionKey] = []
        root = Self.map(root) { node in
            guard case .leaf(var leaf) = node, let key = leaf.session, isGone(key) else { return nil }
            cleared.append(key)
            leaf.session = nil
            return .leaf(leaf)
        }
        return cleared
    }

    /// After a load: fractions back in range, and a focus on no pane moves to the first pane.
    public mutating func normalize() {
        root = Self.map(root) { node in
            guard case .split(var split) = node else { return nil }
            let clamped = Self.clamp(split.fraction)
            guard clamped != split.fraction else { return nil }
            split.fraction = clamped
            return .split(split)
        }
        if leaf(focusedLeafID) == nil { focusedLeafID = leaves[0].id }
    }

    /// Rebuilds the tree bottom-up: `transform` returns a replacement for a node, or `nil` to keep it (its children
    /// already transformed).
    private static func map(_ node: PaneNode, _ transform: (PaneNode) -> PaneNode?) -> PaneNode {
        var node = node
        if case .split(var split) = node {
            split.first = map(split.first, transform)
            split.second = map(split.second, transform)
            node = .split(split)
        }
        return transform(node) ?? node
    }
}

/// Every window's layout, in the order they were opened; what Tether Remote saves and restores (`layout.json` in its
/// own storage). Never empty: closing the last window keeps it, emptied.
public struct PaneWorkspace: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Sendable, Identifiable {
        public let id: UUID
        public var layout: PaneLayout

        public init(id: UUID = UUID(), layout: PaneLayout = PaneLayout()) {
            self.id = id
            self.layout = layout
        }
    }

    /// What selecting a session did.
    public enum Placement: Equatable, Sendable {
        /// The session now shows in this pane; `replaced` is the session it showed before (detach it).
        case placed(windowID: UUID, leafID: UUID, replaced: PaneSessionKey?)
        /// The session was already shown: its pane took the focus (bring its window forward).
        case focused(windowID: UUID, leafID: UUID)
        /// No such window or pane.
        case none
    }

    public private(set) var windows: [Window]

    public init(windowID: UUID = UUID()) {
        windows = [Window(id: windowID)]
    }

    /// Windows as given; call `normalize()` before use if they come from outside.
    public init(windows: [Window]) {
        self.windows = windows
    }

    public func window(_ id: UUID) -> Window? {
        windows.first { $0.id == id }
    }

    public func layout(_ id: UUID) -> PaneLayout? {
        window(id)?.layout
    }

    /// Changes the window `id`'s layout; `nil` when there is no such window.
    @discardableResult
    public mutating func update<R>(_ id: UUID, _ body: (inout PaneLayout) -> R) -> R? {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return nil }
        return body(&windows[index].layout)
    }

    /// The window and pane showing `key`, if any.
    public func locate(_ key: PaneSessionKey) -> (windowID: UUID, leafID: UUID)? {
        for window in windows {
            if let leaf = window.layout.leaf(showing: key) { return (window.id, leaf.id) }
        }
        return nil
    }

    /// Selects `key` from window `windowID` (sidebar, picker, notification): if a pane anywhere already shows it,
    /// that pane takes the focus; otherwise it shows in `leafID` (the window's focused pane by default), which takes
    /// the focus.
    public mutating func place(_ key: PaneSessionKey, in windowID: UUID, leaf leafID: UUID? = nil) -> Placement {
        if let shown = locate(key) {
            update(shown.windowID) { $0.focus(shown.leafID) }
            return .focused(windowID: shown.windowID, leafID: shown.leafID)
        }
        guard let layout = layout(windowID) else { return .none }
        let target = leafID ?? layout.focusedLeafID
        guard let leaf = layout.leaf(target) else { return .none }
        update(windowID) {
            $0.show(key, in: target)
            $0.focus(target)
        }
        return .placed(windowID: windowID, leafID: target, replaced: leaf.session)
    }

    /// A new window with one empty pane (⌘N), or nothing if `id` is already there. Returns `id`.
    @discardableResult
    public mutating func addWindow(_ id: UUID = UUID()) -> UUID {
        if window(id) == nil { windows.append(Window(id: id)) }
        return id
    }

    /// The owner closed window `id`: it is dropped and returns the sessions it showed (detach them), unless it is the
    /// last one: closing it quits the app, so it stays as it is and comes back at the next launch (returns none).
    @discardableResult
    public mutating func closeWindow(_ id: UUID) -> [PaneSessionKey] {
        guard windows.count > 1, let index = windows.firstIndex(where: { $0.id == id }) else { return [] }
        return windows.remove(at: index).layout.leaves.compactMap(\.session)
    }

    /// Clears the panes whose session is gone: its host is live (`listed` has an entry for it) and does not list it.
    /// A host absent from `listed` is not live yet, and its panes wait. Returns the cleared keys.
    @discardableResult
    public mutating func prune(listed: [String: Set<WireID>]) -> [PaneSessionKey] {
        var cleared: [PaneSessionKey] = []
        for index in windows.indices {
            cleared += windows[index].layout.clear { key in
                guard let ids = listed[key.hostID] else { return false }
                return !ids.contains(key.sessionID)
            }
        }
        return cleared
    }

    /// The pane showing `old` shows `new` instead (Restart gives a new session id), or the picker (Delete).
    public mutating func replace(_ old: PaneSessionKey, with new: PaneSessionKey?) {
        guard let shown = locate(old) else { return }
        if let new, locate(new) != nil {
            update(shown.windowID) { $0.show(nil, in: shown.leafID) }
            return
        }
        update(shown.windowID) { $0.show(new, in: shown.leafID) }
    }

    /// After a load: at least one window, no window twice, each session in one pane only (the first wins), fractions
    /// in range and every focus on a pane.
    public mutating func normalize() {
        var seenWindows = Set<UUID>()
        windows = windows.filter { seenWindows.insert($0.id).inserted }
        if windows.isEmpty { windows = [Window()] }
        var seenKeys = Set<PaneSessionKey>()
        for index in windows.indices {
            windows[index].layout.clear { !seenKeys.insert($0).inserted }
            windows[index].layout.normalize()
        }
    }

    // MARK: - File

    private struct File: Codable {
        var version: Int
        var windows: [Window]
    }

    public static func defaultURL(directory: URL) -> URL {
        directory.appending(path: "layout.json")
    }

    /// The saved workspace, normalized; `nil` when the file is missing, unreadable or from an unknown version.
    public static func load(from url: URL) -> PaneWorkspace? {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data), file.version == 1 else { return nil }
        var workspace = PaneWorkspace(windows: file.windows)
        workspace.normalize()
        return workspace
    }

    /// Writes the workspace atomically, creating the directory if needed.
    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(File(version: 1, windows: windows)).write(to: url, options: .atomic)
    }
}
