import Foundation
import Testing
@testable import TetherUI

@Suite struct StickyModifierTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func tapIsOneShotDoubleTapLocksTapAgainReleases() {
        var ctrl = StickyModifier()
        ctrl.tap(at: t0)
        #expect(ctrl.state == .oneShot)
        ctrl.consumed()
        #expect(ctrl.state == .off, "a one-shot ends after one character")

        ctrl.tap(at: t0)
        ctrl.tap(at: t0.addingTimeInterval(0.2))
        #expect(ctrl.state == .locked)
        ctrl.consumed()
        ctrl.consumed()
        #expect(ctrl.state == .locked, "a lock survives typing")
        ctrl.tap(at: t0.addingTimeInterval(5))
        #expect(ctrl.state == .off)
    }

    @Test func aSlowSecondTapReleasesInsteadOfLocking() {
        var alt = StickyModifier()
        alt.tap(at: t0)
        alt.tap(at: t0.addingTimeInterval(1))
        #expect(alt.state == .off)
    }
}

@MainActor @Suite struct TerminalKeyboardModelTests {
    let surface = FakeSurface()

    @Test func theBarHasTheSpecifiedKeysInOrder() {
        #expect(TerminalKeyboardModel.leading == [.escape, .control, .tab])
        #expect(TerminalKeyboardModel.middle == [.up, .down, .left, .right, .alt, .pipe, .tilde, .slash, .dash, .paste])
        #expect(TerminalKeyboardModel.trailing == [.dismiss])
        #expect(TerminalKeyboardModel.Key.allCases.filter(\.repeats) == [.up, .down, .left, .right])
    }

    @Test func plainKeysGoThroughTheSurface() {
        let model = TerminalKeyboardModel()
        model.bind(surface)
        for key in [TerminalKeyboardModel.Key.escape, .tab, .up, .left, .pipe, .dash] { model.tap(key) }
        #expect(surface.keys == [.escape, .tab, .up, .left, .text("|"), .text("-")])
    }

    @Test func modifiersFollowTapsAndTheSurfaceConsumingThem() {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let model = TerminalKeyboardModel(now: { clock })
        model.bind(surface)
        model.tap(.control)
        #expect(model.isActive(.control))
        model.modifierConsumed(controlCleared: true, altCleared: false)
        #expect(!model.isActive(.control), "Ctrl c sent 0x03 and Ctrl is released")

        model.tap(.alt)
        clock.addTimeInterval(0.1)
        model.tap(.alt)
        model.modifierConsumed(controlCleared: false, altCleared: true)
        #expect(model.isActive(.alt), "a locked Alt is re-armed after each character")
        clock.addTimeInterval(2)
        model.tap(.alt)
        #expect(!model.isActive(.alt))
        #expect(surface.keys.isEmpty, "modifiers send nothing by themselves")
    }
}
