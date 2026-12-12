import CoreGraphics
import Foundation
import Testing
import TetherCore
@testable import TetherUI

/// Tether Remote's panes and windows (epic-remote-mac-client story 3): the pure tree, its geometry, the one-pane-per-
/// session rule across windows, the prune of gone sessions and the layout file.
@Suite struct PaneLayoutTests {
    let s1 = PaneSessionKey(hostID: "h1", sessionID: WireID.makeV7())
    let s2 = PaneSessionKey(hostID: "h1", sessionID: WireID.makeV7())
    let s3 = PaneSessionKey(hostID: "h2", sessionID: WireID.makeV7())

    // MARK: - Split and geometry

    @Test func aNewLayoutIsOneFocusedEmptyPane() {
        let layout = PaneLayout()
        #expect(layout.leaves.count == 1)
        #expect(layout.focusedLeaf.id == layout.leaves[0].id)
        #expect(layout.focusedLeaf.session == nil)
    }

    @Test func splitRightAddsAnEmptyFocusedPaneOnTheRight() throws {
        var layout = PaneLayout(session: s1)
        let first = layout.focusedLeafID
        let added = layout.split(.horizontal)
        #expect(layout.leaves.map(\.id) == [first, added])
        #expect(layout.focusedLeafID == added)
        #expect(layout.leaf(added)?.session == nil, "the new pane shows the picker")
        #expect(layout.leaf(first)?.session == s1, "the split pane keeps its session")
        let frames = layout.frames()
        #expect(try #require(frames[first]) == CGRect(x: 0, y: 0, width: 0.5, height: 1))
        #expect(try #require(frames[added]) == CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
    }

    @Test func splitDownAddsAnEmptyFocusedPaneBelow() throws {
        var layout = PaneLayout(session: s1)
        let first = layout.focusedLeafID
        let added = layout.split(.vertical)
        let frames = layout.frames(in: CGRect(x: 0, y: 0, width: 800, height: 600))
        #expect(try #require(frames[first]) == CGRect(x: 0, y: 0, width: 800, height: 300))
        #expect(try #require(frames[added]) == CGRect(x: 0, y: 300, width: 800, height: 300), "below = larger y")
    }

    @Test func splittingANestedPaneSplitsOnlyThatPane() throws {
        var layout = PaneLayout()
        let a = layout.focusedLeafID
        let b = layout.split(.horizontal)
        let c = layout.split(.vertical)
        #expect(layout.leaves.map(\.id) == [a, b, c])
        let frames = layout.frames()
        #expect(try #require(frames[a]) == CGRect(x: 0, y: 0, width: 0.5, height: 1))
        #expect(try #require(frames[b]) == CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        #expect(try #require(frames[c]) == CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
    }

    @Test func fractionsMoveTheDividerAndAreClamped() throws {
        var layout = PaneLayout()
        let a = layout.focusedLeafID
        _ = layout.split(.horizontal)
        guard case .split(let split) = layout.root else {
            Issue.record("expected a split root")
            return
        }
        layout.setFraction(0.3, split: split.id)
        #expect(try #require(layout.frames()[a]).width == 0.3)
        layout.setFraction(0.95, split: split.id)
        #expect(layout.splitNode(split.id)?.fraction == PaneLayout.maxFraction)
        layout.setFraction(0.01, split: split.id)
        #expect(layout.splitNode(split.id)?.fraction == PaneLayout.minFraction)
    }

    // MARK: - Directional focus

    @Test func focusMovesToTheNeighbourInThatDirection() {
        var layout = PaneLayout()
        let a = layout.focusedLeafID
        let b = layout.split(.horizontal)
        let c = layout.split(.vertical)        // a | (b over c), c focused
        let r1 = layout.moveFocus(.up)
        #expect(r1)
        #expect(layout.focusedLeafID == b)
        let r2 = layout.moveFocus(.down)
        #expect(r2)
        #expect(layout.focusedLeafID == c)
        let r3 = layout.moveFocus(.left)
        #expect(r3)
        #expect(layout.focusedLeafID == a)
        let r4 = layout.moveFocus(.left)
        #expect(!r4, "nothing there: no change")
        let r5 = layout.moveFocus(.up)
        #expect(!r5)
        #expect(layout.focusedLeafID == a)
    }

    @Test func aTieGoesToTheFirstPaneInReadingOrder() {
        var layout = PaneLayout()
        let a = layout.focusedLeafID
        let b = layout.split(.horizontal)
        _ = layout.split(.vertical)
        layout.focus(a)
        let r6 = layout.moveFocus(.right)
        #expect(r6)
        #expect(layout.focusedLeafID == b, "b and c touch a equally: the upper one wins")
    }

    @Test func theNearestPaneWinsOverAFartherOne() {
        var layout = PaneLayout()
        let a = layout.focusedLeafID
        let b = layout.split(.horizontal)
        let c = layout.split(.horizontal)      // a | (b | c)
        layout.focus(a)
        let r7 = layout.moveFocus(.right)
        #expect(r7)
        #expect(layout.focusedLeafID == b)
        let r8 = layout.moveFocus(.right)
        #expect(r8)
        #expect(layout.focusedLeafID == c)
        let r9 = layout.moveFocus(.down)
        #expect(!r9)
    }

    @Test func focusingAnUnknownPaneChangesNothing() {
        var layout = PaneLayout()
        let a = layout.focusedLeafID
        let r10 = layout.focus(UUID())
        #expect(!r10)
        #expect(layout.focusedLeafID == a)
    }

    // MARK: - Close

    @Test func closingAPaneGivesItsSpaceToItsSibling() throws {
        var layout = PaneLayout(session: s1)
        let a = layout.focusedLeafID
        let b = layout.split(.horizontal)
        layout.show(s2, in: b)
        let m1 = layout.close(b)
        #expect(m1 == .closed)
        #expect(layout.leaves.map(\.id) == [a])
        #expect(layout.focusedLeafID == a)
        #expect(try #require(layout.frames()[a]) == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func closingTheFocusedNestedPaneFocusesItsNeighbour() {
        var layout = PaneLayout()
        let a = layout.focusedLeafID
        let b = layout.split(.horizontal)
        let c = layout.split(.vertical)        // a | (b over c)
        let m2 = layout.close(c)
        #expect(m2 == .closed)
        #expect(layout.leaves.map(\.id) == [a, b])
        #expect(layout.focusedLeafID == b)
        layout.focus(a)
        let m3 = layout.close(b)
        #expect(m3 == .closed)
        #expect(layout.focusedLeafID == a, "closing an unfocused pane keeps the focus")
    }

    @Test func closingTheLastPaneClearsItAndSaysSo() {
        var layout = PaneLayout(session: s1)
        let a = layout.focusedLeafID
        let m4 = layout.close(a)
        #expect(m4 == .lastPane)
        #expect(layout.leaves.count == 1)
        #expect(layout.focusedLeaf.session == nil, "the pane is cleared before its window closes")
        let m5 = layout.close(UUID())
        #expect(m5 == .notFound)
    }

    // MARK: - One pane per session, across windows

    @Test func placingShowsTheSessionInTheFocusedPane() {
        var workspace = PaneWorkspace()
        let w1 = workspace.windows[0].id
        let leaf = workspace.layout(w1)!.focusedLeafID
        let m6 = workspace.place(s1, in: w1)
        #expect(m6 == .placed(windowID: w1, leafID: leaf, replaced: nil))
        let m7 = workspace.place(s2, in: w1)
        #expect(m7 == .placed(windowID: w1, leafID: leaf, replaced: s1),
                "the focused pane swaps its session; the old one is only detached")
        #expect(workspace.locate(s2)?.leafID == leaf)
        #expect(workspace.locate(s1) == nil)
    }

    @Test func aSessionShownElsewhereFocusesThatPaneInstead() {
        var workspace = PaneWorkspace()
        let w1 = workspace.windows[0].id
        let w2 = workspace.addWindow()
        _ = workspace.place(s1, in: w1)
        let shown = workspace.layout(w1)!.focusedLeafID
        workspace.update(w1) { _ = $0.split(.horizontal) }
        let m8 = workspace.place(s1, in: w2)
        #expect(m8 == .focused(windowID: w1, leafID: shown))
        #expect(workspace.layout(w2)?.focusedLeaf.session == nil, "window B is untouched")
        #expect(workspace.layout(w1)?.focusedLeafID == shown, "A's pane takes the focus back")
        #expect(workspace.windows.flatMap(\.layout.leaves).filter { $0.session == s1 }.count == 1)
    }

    @Test func pickingIntoAGivenPane() {
        var workspace = PaneWorkspace()
        let w1 = workspace.windows[0].id
        let a = workspace.layout(w1)!.focusedLeafID
        let b = workspace.update(w1) { $0.split(.vertical) }!
        let m9 = workspace.place(s3, in: w1, leaf: a)
        #expect(m9 == .placed(windowID: w1, leafID: a, replaced: nil))
        #expect(workspace.layout(w1)?.focusedLeafID == a, "the picked pane takes the focus")
        #expect(workspace.layout(w1)?.leaf(b)?.session == nil)
    }

    // MARK: - Prune

    @Test func aSessionIsGoneOnlyWhenItsLiveHostDoesNotListIt() {
        var workspace = PaneWorkspace()
        let w1 = workspace.windows[0].id
        _ = workspace.place(s1, in: w1)
        let b = workspace.update(w1) { $0.split(.horizontal) }!
        _ = workspace.place(s2, in: w1, leaf: b)
        let c = workspace.update(w1) { $0.split(.vertical) }!
        _ = workspace.place(s3, in: w1, leaf: c)
        // h1 is live and lists s1 only; h2 is not live yet (absent): its pane waits.
        let cleared = workspace.prune(listed: ["h1": [s1.sessionID]])
        #expect(cleared == [s2])
        #expect(workspace.locate(s1) != nil)
        #expect(workspace.locate(s2) == nil)
        #expect(workspace.layout(w1)?.leaf(b)?.session == nil, "the pane stays, on the picker")
        #expect(workspace.locate(s3) != nil)
        let m10 = workspace.prune(listed: ["h1": [s1.sessionID]])
        #expect(m10.isEmpty)
    }

    @Test func restartReKeysThePaneAndDeleteClearsIt() {
        var workspace = PaneWorkspace()
        let w1 = workspace.windows[0].id
        _ = workspace.place(s1, in: w1)
        let leaf = workspace.locate(s1)!.leafID
        workspace.replace(s1, with: s2)
        #expect(workspace.locate(s2)?.leafID == leaf)
        workspace.replace(s2, with: nil)
        #expect(workspace.layout(w1)?.leaf(leaf)?.session == nil)
    }

    // MARK: - Windows

    @Test func closingOneOfSeveralWindowsDropsIt() {
        var workspace = PaneWorkspace()
        let w1 = workspace.windows[0].id
        let w2 = workspace.addWindow()
        _ = workspace.place(s1, in: w2)
        let m11 = workspace.closeWindow(w2)
        #expect(m11 == [s1])
        #expect(workspace.windows.map(\.id) == [w1])
    }

    /// Closing the last window quits the app: its panes and sessions come back at the next launch.
    @Test func closingTheLastWindowKeepsItsLayout() {
        var workspace = PaneWorkspace()
        let w1 = workspace.windows[0].id
        _ = workspace.place(s1, in: w1)
        _ = workspace.update(w1) { $0.split(.horizontal) }
        let before = workspace.windows[0].layout
        let m12 = workspace.closeWindow(w1)
        #expect(m12.isEmpty)
        #expect(workspace.windows.count == 1)
        #expect(workspace.windows[0].id == w1)
        #expect(workspace.windows[0].layout == before)
        #expect(workspace.windows[0].layout.leaves.count == 2)
        let m13 = workspace.closeWindow(UUID())
        #expect(m13.isEmpty)
    }

    @Test func addingAnExistingWindowKeepsOneEntry() {
        var workspace = PaneWorkspace()
        let w1 = workspace.windows[0].id
        workspace.addWindow(w1)
        #expect(workspace.windows.count == 1)
    }

    // MARK: - Normalize, persistence

    @Test func normalizeKeepsTheFirstPaneOfADuplicateAndRepairsTheRest() throws {
        let w1 = PaneWorkspace.Window(layout: PaneLayout(session: s1))
        let w2 = PaneWorkspace.Window(layout: PaneLayout(session: s1))
        var workspace = PaneWorkspace(windows: [w1, w2])
        workspace.normalize()
        #expect(workspace.layout(w1.id)?.focusedLeaf.session == s1)
        #expect(workspace.layout(w2.id)?.focusedLeaf.session == nil)

        var empty = PaneWorkspace(windows: [])
        empty.normalize()
        #expect(empty.windows.count == 1, "never zero windows")
    }

    @Test func normalizeRepairsADanglingFocusAndOutOfRangeFractions() throws {
        var layout = PaneLayout()
        let a = layout.focusedLeafID
        _ = layout.split(.horizontal)
        let json = String(decoding: try JSONEncoder().encode(layout), as: UTF8.self)
            .replacingOccurrences(of: "\"fraction\":0.5", with: "\"fraction\":3")
            .replacingOccurrences(of: "\"focusedLeafID\":\"\(layout.focusedLeafID.uuidString)\"",
                                  with: "\"focusedLeafID\":\"\(UUID().uuidString)\"")
        var decoded = try JSONDecoder().decode(PaneLayout.self, from: Data(json.utf8))
        decoded.normalize()
        #expect(decoded.focusedLeafID == a, "a focus on no pane falls back to the first pane")
        guard case .split(let split) = decoded.root else {
            Issue.record("expected a split root")
            return
        }
        #expect(split.fraction == PaneLayout.maxFraction)
    }

    @Test func theWorkspaceRoundTripsThroughItsFile() throws {
        var workspace = PaneWorkspace()
        let w1 = workspace.windows[0].id
        _ = workspace.place(s1, in: w1)
        let b = workspace.update(w1) { $0.split(.horizontal) }!
        _ = workspace.place(s3, in: w1, leaf: b)
        if case .split(let split) = workspace.layout(w1)!.root {
            workspace.update(w1) { $0.setFraction(0.62, split: split.id) }
        }
        let w2 = workspace.addWindow()
        _ = workspace.place(s2, in: w2)

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "PaneLayoutTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = PaneWorkspace.defaultURL(directory: directory)
        #expect(PaneWorkspace.load(from: url) == nil, "no file yet")
        try workspace.save(to: url)
        let loaded = try #require(PaneWorkspace.load(from: url))
        #expect(loaded == workspace)
        #expect(loaded.windows.map(\.id) == [w1, w2])
    }

    @Test func anUnreadableFileLoadsAsNothing() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "PaneLayoutTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = PaneWorkspace.defaultURL(directory: directory)
        try Data("{\"windows\": [".utf8).write(to: url)
        #expect(PaneWorkspace.load(from: url) == nil)
    }
}
