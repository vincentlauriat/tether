import Testing
@testable import TetherUI

/// Story 2.6: the window shell follows the size class; the session shortcuts follow the sidebar order.
@Suite struct AdaptiveLayoutTests {
    @Test func regularWidthIsTheSplitViewAndEverythingElseTheStack() {
        #expect(ShellLayoutPolicy.shell(width: .regular) == .split)
        #expect(ShellLayoutPolicy.shell(width: .compact) == .stack, "Slide Over, narrow split, iPhone")
        #expect(ShellLayoutPolicy.shell(width: .unspecified) == .stack)
    }

    @Test func commandNumberPicksTheNthSessionInSidebarOrder() {
        let order = ["a", "b", "c"]
        #expect(SessionOrder.numbered(1, in: order) == "a")
        #expect(SessionOrder.numbered(3, in: order) == "c")
        #expect(SessionOrder.numbered(4, in: order) == nil, "⌘4 with three sessions does nothing")
        #expect(SessionOrder.numbered(0, in: order) == nil)
        #expect(SessionOrder.numbered(1, in: [String]()) == nil)
    }

    @Test func previousAndNextWrapAndStartFromTheEnds() {
        let order = ["a", "b", "c"]
        #expect(SessionOrder.neighbor(of: "a", offset: 1, in: order) == "b")
        #expect(SessionOrder.neighbor(of: "c", offset: 1, in: order) == "a", "⌘] on the last wraps")
        #expect(SessionOrder.neighbor(of: "a", offset: -1, in: order) == "c", "⌘[ on the first wraps")
        #expect(SessionOrder.neighbor(of: nil, offset: 1, in: order) == "a")
        #expect(SessionOrder.neighbor(of: nil, offset: -1, in: order) == "c")
        #expect(SessionOrder.neighbor(of: "gone", offset: 1, in: order) == "a", "a session no longer listed")
        #expect(SessionOrder.neighbor(of: "a", offset: 1, in: [String]()) == nil)
    }

    @Test func optionAsMetaIsOnByDefaultAndKept() {
        let suite = "tether.tests.meta.\(UInt64.random(in: 0...UInt64.max))"
        let preference = TerminalOptionAsMetaPreference(suite: suite)
        #expect(preference.isOn, "on by default (EXPERIENCE.md)")
        preference.isOn = false
        #expect(TerminalOptionAsMetaPreference(suite: suite).isOn == false)
        preference.isOn = true
        #expect(TerminalOptionAsMetaPreference(suite: suite).isOn)
    }
}

/// Story 2.7: the iPhone Duo's displays and hinge.
@Suite struct HingeLayoutTests {
    let half = Double.pi / 2

    @Test func outerAndInnerDisplaysFollowTheSizeClass() {
        #expect(ShellLayoutPolicy.layout(width: .compact, hinge: HingeReading(status: .closed, angle: 0), fold: .vertical)
            == WindowLayout(shell: .stack))
        #expect(ShellLayoutPolicy.layout(width: .regular, hinge: HingeReading(status: .fullyOpen, angle: .pi),
                                         fold: .horizontal) == WindowLayout(shell: .split))
    }

    @Test func halfOpenHeldLaptopStyleIsTabletop() {
        let layout = ShellLayoutPolicy.layout(width: .regular, hinge: HingeReading(status: .partiallyOpen, angle: half),
                                              fold: .horizontal)
        #expect(layout == WindowLayout(shell: .split, tabletop: true))
        #expect(ShellLayoutPolicy.layout(width: .regular, hinge: HingeReading(status: .partiallyOpen), fold: .horizontal)
            .tabletop, "an unknown angle trusts the status")
    }

    @Test func otherPosturesKeepTheNormalLayout() {
        #expect(!ShellLayoutPolicy.layout(width: .regular, hinge: HingeReading(status: .partiallyOpen, angle: half),
                                          fold: .vertical).tabletop, "held like a book")
        #expect(!ShellLayoutPolicy.layout(width: .regular, hinge: HingeReading(status: .partiallyOpen, angle: 2.97),
                                          fold: .horizontal).tabletop, "almost flat")
        #expect(!ShellLayoutPolicy.layout(width: .regular, hinge: HingeReading(status: .partiallyOpen, angle: 0.17),
                                          fold: .horizontal).tabletop, "almost shut")
        #expect(!ShellLayoutPolicy.layout(width: .regular, hinge: HingeReading(status: .fullyOpen, angle: .pi),
                                          fold: .horizontal).tabletop)
        #expect(!ShellLayoutPolicy.layout(width: .compact, hinge: HingeReading(status: .closed), fold: .horizontal)
            .tabletop)
    }

    @Test func noHingeIsTheNormalLayout() {
        #expect(ShellLayoutPolicy.layout(width: .regular, hinge: nil, fold: .horizontal) == WindowLayout(shell: .split))
        #expect(ShellLayoutPolicy.layout(width: .compact, hinge: HingeReading(status: .unknown), fold: .horizontal)
            == WindowLayout(shell: .stack), "an unknown status (iOS 27.0, no hinge)")
    }
}
