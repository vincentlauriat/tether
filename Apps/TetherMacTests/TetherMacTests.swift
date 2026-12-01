import Foundation
import AppKit
import Testing
import TetherUI
@testable import TetherMac

@Suite struct TetherMacTests {
    @Test func hostAppHasTheMacBundleIdentifier() {
        #expect(Bundle.main.bundleIdentifier == "fr.lauriat.tether.mac")
    }

    @Test func hostAppEmbedsTheDaemon() {
        let daemon = Bundle.main.bundleURL.appending(path: "Contents/MacOS/tetherd")
        #expect(FileManager.default.isExecutableFile(atPath: daemon.path))
    }

    /// AC1, package half: SMAppService.agent(plistName:) finds this plist in Contents/Library/LaunchAgents.
    @Test func hostAppEmbedsTheLaunchAgent() throws {
        let url = Bundle.main.bundleURL
            .appending(path: "Contents/Library/LaunchAgents/\(LaunchAgentDaemon.plistName)")
        let plist = try #require(NSDictionary(contentsOf: url) as? [String: Any])
        #expect(plist["Label"] as? String == "fr.lauriat.tether.daemon")
        #expect(plist["BundleProgram"] as? String == "Contents/MacOS/tetherd")
        #expect(plist["KeepAlive"] as? Bool == true)
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect(plist["AssociatedBundleIdentifiers"] as? [String] == ["fr.lauriat.tether.mac"])
    }

    @Test func launchAgentIsNotCopiedAsAResource() {
        #expect(Bundle.main.url(forResource: "fr.lauriat.tether.daemon", withExtension: "plist") == nil)
    }

    /// Hosted by XCTest, the app never registers the agent or dials the host.
    @MainActor @Test func testsNeverTouchLaunchd() {
        #expect(AppController.isHostedByTests)
        let controller = AppController()
        #expect(controller.daemon is InertDaemon)
        controller.launch()
        #expect(controller.link == nil)
    }

    @Test func everyRegistrationStateHasAReason() {
        #expect(DaemonRegistration.requiresApproval.reason == "Approve Tether in System Settings → General → Login Items.")
        for state in [DaemonRegistration.notRegistered, .enabled, .requiresApproval, .notFound] {
            #expect(state.reason?.isEmpty == false)
        }
    }

    @Test func glyphVariantsAreTemplates() {
        for variant in [TetherUI.MenuBarGlyphVariant.normal, .attention, .notRunning] {
            let image = MenuBarGlyph.image(variant)
            #expect(image.isTemplate)
            #expect(image.size == NSSize(width: 18, height: 18))
        }
    }
}
