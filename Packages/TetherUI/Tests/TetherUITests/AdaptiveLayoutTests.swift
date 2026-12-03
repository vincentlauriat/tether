import Foundation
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

/// Real iPhone Duo readings (posture probe, 2026-12-03), one line per posture the owner labelled. The simulator
/// cannot fold and the e2e script forces the fold axis, so these are the only check of the screen → axis mapping.
@Suite struct DuoPostureFixtureTests {
    struct Reading: Decodable {
        let label, hinge, angleDeg, screen, hClass, interfaceOrientation: String
    }

    static func readings() throws -> [Reading] {
        let url = try #require(Bundle.module.url(forResource: "duo-posture-probe-2026-12-03", withExtension: "jsonl",
                                                 subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
            try JSONDecoder().decode(Reading.self, from: Data($0.utf8))
        }
    }

    static func layout(_ r: Reading) -> WindowLayout {
        let size = r.screen.split(separator: "x").compactMap { Double($0) }
        let status: HingeStatus = switch r.hinge {
        case "closed": .closed
        case "partiallyOpen": .partiallyOpen
        case "fullyOpen": .fullyOpen
        default: .unknown
        }
        let hinge = HingeReading(status: status, angle: Double(r.angleDeg).map { $0 * .pi / 180 })
        return ShellLayoutPolicy.layout(width: r.hClass == "regular" ? .regular : .compact, hinge: hinge,
                                        fold: ShellLayoutPolicy.foldAxis(screenWidth: size[0], screenHeight: size[1]),
                                        screenLandscape: size[0] > size[1])
    }

    @Test func everyLabelledPostureGetsItsLayout() throws {
        let readings = try Self.readings()
        #expect(Set(readings.map(\.label)) == ["folded", "half-open", "open-landscape", "open-portrait", "tent"])
        for r in readings {
            let expected: WindowLayout = switch r.label {
            case "folded": WindowLayout(shell: .stack)
            case "half-open": WindowLayout(shell: .split, tabletop: true)
            case "open-landscape", "open-portrait": WindowLayout(shell: .split)
            default: WindowLayout(shell: .stack, tent: true)
            }
            #expect(Self.layout(r) == expected, "\(r.label): \(r.hinge) \(r.angleDeg)° on \(r.screen)")
        }
    }

    @Test func theInnerDisplayFoldsAcrossItsLongSide() {
        #expect(ShellLayoutPolicy.foldAxis(screenWidth: 669, screenHeight: 951) == .horizontal)
        #expect(ShellLayoutPolicy.foldAxis(screenWidth: 951, screenHeight: 669) == .vertical)
    }
}

/// Story 2.7: unfolding passes through the tent angles; only a held tent changes the layout.
@MainActor @Suite struct SettledWindowLayoutTests {
    @Test func aBriefTentIsIgnoredAndAHeldOneApplies() async throws {
        let settled = SettledWindowLayout(WindowLayout(shell: .stack), tentSettle: .milliseconds(80))
        settled.propose(WindowLayout(shell: .stack, tent: true))
        settled.propose(WindowLayout(shell: .split))
        #expect(settled.layout == WindowLayout(shell: .split), "other changes apply at once")
        try await Task.sleep(for: .milliseconds(200))
        #expect(settled.layout == WindowLayout(shell: .split), "the passing tent was dropped")

        settled.propose(WindowLayout(shell: .stack, tent: true))
        #expect(!settled.layout.tent)
        try await Task.sleep(for: .milliseconds(200))
        #expect(settled.layout.tent)
        settled.propose(WindowLayout(shell: .stack))
        #expect(settled.layout == WindowLayout(shell: .stack), "leaving the tent is immediate")
    }
}

/// The tent rule on its own: outer display, landscape, folded between 15° and 120°.
@Suite struct TentLayoutTests {
    @Test func tentNeedsTheOuterDisplayInLandscapeAndAFoldedHinge() {
        let tent = HingeReading(status: .closed, angle: 0.59)
        #expect(ShellLayoutPolicy.layout(width: .compact, hinge: tent, fold: .vertical, screenLandscape: true).tent)
        #expect(!ShellLayoutPolicy.layout(width: .compact, hinge: tent, fold: .horizontal, screenLandscape: false).tent,
                "portrait: an unfold passing through")
        #expect(!ShellLayoutPolicy.layout(width: .regular, hinge: tent, fold: .vertical, screenLandscape: true).tent)
        #expect(!ShellLayoutPolicy.layout(width: .compact, hinge: HingeReading(status: .closed, angle: 0),
                                          fold: .vertical, screenLandscape: true).tent, "folded flat on a table")
    }

    @Test func onlyAClosedHingeOnACompactWindowIsATent() {
        let landscape = { (width: WidthClass, hinge: HingeReading) in
            ShellLayoutPolicy.layout(width: width, hinge: hinge, fold: .vertical, screenLandscape: true).tent
        }
        #expect(!landscape(.compact, HingeReading(status: .partiallyOpen, angle: 1.75)), "unfolding, or a narrow window")
        #expect(!landscape(.unspecified, HingeReading(status: .closed, angle: 0.59)), "size class not resolved yet")
    }

    @Test func theTentHoldsAtItsEdges() {
        let edge = HingeReading(status: .closed, angle: 2.0)   // 115°: past the entry range, inside the hold range
        #expect(!ShellLayoutPolicy.layout(width: .compact, hinge: edge, fold: .vertical, screenLandscape: true).tent)
        #expect(ShellLayoutPolicy.layout(width: .compact, hinge: edge, fold: .vertical, screenLandscape: true,
                                         wasTent: true).tent)
    }

    @Test func theOuterDisplayIsNeverTabletop() {
        #expect(!ShellLayoutPolicy.layout(width: .compact, hinge: HingeReading(status: .partiallyOpen, angle: 1.57),
                                          fold: .horizontal).tabletop)
    }
}
