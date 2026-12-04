import Foundation
import Testing
@testable import TetherMac

@MainActor @Suite struct DockPresenceTests {
    private func window(panel: Bool = false, titled: Bool = true, visible: Bool = true,
                        minimized: Bool = false) -> DockWindowTraits {
        DockWindowTraits(isPanel: panel, isTitled: titled, isVisible: visible, isMiniaturized: minimized)
    }

    @Test func noWindowHidesTheDockIcon() {
        #expect(!DockPresence.wantsDock([]))
    }

    @Test func theMenuBarPanelAloneHidesTheDockIcon() {
        #expect(!DockPresence.wantsDock([window(panel: true), window(titled: false)]))
    }

    @Test func aVisibleTitledWindowShowsTheDockIcon() {
        #expect(DockPresence.wantsDock([window(panel: true), window()]))
    }

    @Test func aMinimizedWindowKeepsTheDockIcon() {
        #expect(DockPresence.wantsDock([window(visible: false, minimized: true)]))
    }

    @Test func hidingTheAppKeepsTheDockIcon() {
        #expect(DockPresence.wantsDock([window(visible: false)], appHidden: true))
        #expect(!DockPresence.wantsDock([window(panel: true, visible: false)], appHidden: true))
    }

    @Test func aClosedWindowHidesTheDockIcon() {
        #expect(!DockPresence.wantsDock([window(visible: false)]))
    }
}

@MainActor @Suite struct LoginItemModelTests {
    private func defaults() -> UserDefaults {
        let name = "LoginItemModelTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func firstLaunchFromApplicationsRegisters() {
        let item = InertLoginItem()
        let model = LoginItemModel(item: item, defaults: defaults(),
                                   bundleURL: URL(filePath: "/Applications/TetherMac.app"))
        model.registerOnFirstInstalledLaunch()
        #expect(item.isEnabled)
        #expect(model.isEnabled)
    }

    @Test func aBuildOutsideApplicationsNeverRegisters() {
        let item = InertLoginItem()
        let model = LoginItemModel(item: item, defaults: defaults(),
                                   bundleURL: URL(filePath: "/Users/x/Library/Developer/Xcode/DerivedData/T/TetherMac.app"))
        model.registerOnFirstInstalledLaunch()
        #expect(!model.isInstalled)
        #expect(!item.isEnabled)
    }

    @Test func aFailedRegistrationIsTriedAgainNextLaunch() {
        let store = defaults()
        let url = URL(filePath: "/Applications/TetherMac.app")
        let failing = FailingLoginItem()
        let first = LoginItemModel(item: failing, defaults: store, bundleURL: url)
        first.registerOnFirstInstalledLaunch()
        #expect(first.errorMessage != nil)
        let item = InertLoginItem()
        LoginItemModel(item: item, defaults: store, bundleURL: url).registerOnFirstInstalledLaunch()
        #expect(item.isEnabled)
    }

    @Test func turningItOffSticksAcrossLaunches() {
        let store = defaults()
        let item = InertLoginItem()
        let url = URL(filePath: "/Applications/TetherMac.app")
        let first = LoginItemModel(item: item, defaults: store, bundleURL: url)
        first.registerOnFirstInstalledLaunch()
        first.setEnabled(false)
        LoginItemModel(item: item, defaults: store, bundleURL: url).registerOnFirstInstalledLaunch()
        #expect(!item.isEnabled)
    }
}

@MainActor private final class FailingLoginItem: LoginItemControlling {
    struct Refused: Error {}
    var isEnabled: Bool { false }
    var requiresApproval: Bool { false }
    func register() throws { throw Refused() }
    func unregister() throws {}
}
