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
