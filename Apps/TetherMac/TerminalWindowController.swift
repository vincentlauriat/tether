import AppKit
import Observation
import SwiftUI
import TetherCore
import TetherUI

/// Open terminal windows, one per session (EXPERIENCE.md#mac: double-click, ⌘O, New Session). Closing a window
/// detaches; the session keeps running in tetherd (R7 AC3).
@MainActor @Observable
final class TerminalWindows {
    static let tabbingIdentifier = "fr.lauriat.tether.terminal"

    @ObservationIgnored private weak var controller: AppController?
    @ObservationIgnored private(set) var windows: [WireID: TerminalWindowController] = [:]
    /// The terminal window that is key, for the Terminal menu.
    private(set) var key: TerminalWindowController?

    init(controller: AppController) {
        self.controller = controller
    }

    /// Brings the session's window forward, or opens one — as a tab of `anchor` when given.
    @discardableResult
    func open(_ session: SessionInfo, tabbedWith anchor: TerminalWindowController? = nil) -> TerminalWindowController? {
        if let existing = windows[session.sessionID] {
            existing.showWindow(nil)
            return existing
        }
        guard let controller, let link = controller.link else { return nil }
        let model = TerminalSessionModel(session: session, surface: SwiftTermSurface(), control: link)
        let window = TerminalWindowController(model: model, actions: self)
        windows[session.sessionID] = window
        if let anchor, let anchorWindow = anchor.window, let newWindow = window.window {
            anchorWindow.addTabbedWindow(newWindow, ordered: .above)
        }
        window.showWindow(nil)
        return window
    }

    /// Tracks the key terminal window and tells the host (`host.session_focus`): while a session's window is key,
    /// its permission requests stay on this Mac's own prompt (AD-10).
    fileprivate func became(key window: TerminalWindowController, _ isKey: Bool) {
        let sessionID = window.model.sessionID
        if isKey {
            key = window
            controller?.link?.setSessionFocus(sessionID, focused: true)
        } else if key === window {
            key = nil
            controller?.link?.setSessionFocus(sessionID, focused: false)
        }
    }
}

/// What a terminal window asks of the app beyond its session's stream.
@MainActor
protocol TerminalWindowActions: AnyObject {
    func newTab(from window: TerminalWindowController)
    func restart(_ window: TerminalWindowController)
    func windowClosed(_ window: TerminalWindowController)
    func windowKeyChanged(_ window: TerminalWindowController, isKey: Bool)
}

extension TerminalWindows: TerminalWindowActions {
    func newTab(from window: TerminalWindowController) { controller?.newSessionTab() }
    func restart(_ window: TerminalWindowController) { controller?.restart(window) }

    func windowClosed(_ window: TerminalWindowController) {
        let id = window.model.sessionID
        if windows[id] === window { windows[id] = nil }
        became(key: window, false)
    }

    func windowKeyChanged(_ window: TerminalWindowController, isKey: Bool) {
        became(key: window, isKey)
    }
}

/// One native terminal window (R7): the opaque grid with a 4 pt inset, the connection capsule floating over its top
/// edge, and the exited footer (DESIGN.md terminal-canvas, connection-capsule; EXPERIENCE.md#empty-and-error-states).
@MainActor
final class TerminalWindowController: NSWindowController, NSWindowDelegate {
    let model: TerminalSessionModel
    private weak var actions: (any TerminalWindowActions)?
    private let canvas: TerminalCanvasView

    init(model: TerminalSessionModel, actions: any TerminalWindowActions) {
        self.model = model
        self.actions = actions
        canvas = TerminalCanvasView(surface: model.surface)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 460),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.tabbingMode = .preferred
        window.tabbingIdentifier = TerminalWindows.tabbingIdentifier
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 320, height: 160)
        window.contentView = canvas
        super.init(window: window)
        window.delegate = self
        window.setFrameAutosaveName("")
        window.center()

        canvas.installChrome(TerminalChrome(model: model, actions: ChromeActions(
            copyOutput: { [weak self] in self?.copyOutput() },
            close: { [weak self] in self?.close() },
            restart: { [weak self] in
                guard let self else { return }
                self.actions?.restart(self)
            })))
        model.surface.onClipboardCopy = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        updateTitle()
        observeTitle()
        model.open()
        window.makeFirstResponder(model.surface.view)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func updateTitle() {
        window?.title = model.title
        window?.subtitle = model.session.cwd ?? ""
    }

    private func observeTitle() {
        withObservationTracking {
            _ = model.title
            _ = model.session.cwd
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateTitle()
                self?.observeTitle()
            }
        }
    }

    // MARK: - Commands (Terminal menu, responder chain)

    func biggerFont() { model.surface.fontSize = TerminalFontSize.bigger(model.surface.fontSize) }
    func smallerFont() { model.surface.fontSize = TerminalFontSize.smaller(model.surface.fontSize) }
    func clearLocalView() { model.clearLocalView() }

    var optionAsMeta: Bool {
        get { model.surface.optionAsMeta }
        set { model.surface.optionAsMeta = newValue }
    }

    func copyOutput() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.outputText(), forType: .string)
    }

    /// ⌘T with native tabbing: a new session as a tab of this window.
    override func newWindowForTab(_ sender: Any?) {
        actions?.newTab(from: self)
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        actions?.windowKeyChanged(self, isKey: true)
        model.focused()
    }

    func windowDidResignKey(_ notification: Notification) {
        actions?.windowKeyChanged(self, isKey: false)
    }

    func windowWillClose(_ notification: Notification) {
        model.close()
        actions?.windowClosed(self)
    }
}

/// The window's content: an opaque canvas in the palette's background, the grid inset by 4 pt, the footer below
/// it and the capsule over its top edge. It follows the system appearance (Tether Day / Tether Night).
@MainActor
final class TerminalCanvasView: NSView {
    static let inset: CGFloat = 4
    private let surface: any TerminalSurface
    private var footer: NSHostingView<TerminalFooterHost>?

    init(surface: any TerminalSurface) {
        self.surface = surface
        super.init(frame: .zero)
        wantsLayer = true
        // The host view holds the grid and letter-boxes it while another device owns the size (AD-8).
        let grid = surface.hostView
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: topAnchor, constant: Self.inset),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
        ])
        applyTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func installChrome(_ chrome: TerminalChrome) {
        let footer = NSHostingView(rootView: TerminalFooterHost(chrome: chrome))
        footer.sizingOptions = [.intrinsicContentSize]
        footer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(footer)
        let capsule = NSHostingView(rootView: TerminalCapsuleHost(chrome: chrome))
        capsule.sizingOptions = [.intrinsicContentSize]
        capsule.translatesAutoresizingMaskIntoConstraints = false
        addSubview(capsule)
        NSLayoutConstraint.activate([
            footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor),
            surface.hostView.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -Self.inset),
            capsule.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            capsule.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
        self.footer = footer
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    private func applyTheme() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let theme = TerminalTheme.forAppearance(dark: dark)
        surface.theme = theme
        layer?.backgroundColor = NSColor(srgbRed: CGFloat(theme.background.red) / 255,
                                         green: CGFloat(theme.background.green) / 255,
                                         blue: CGFloat(theme.background.blue) / 255, alpha: 1).cgColor
    }
}

struct ChromeActions {
    var copyOutput: @MainActor () -> Void
    var close: @MainActor () -> Void
    var restart: @MainActor () -> Void
}

/// The SwiftUI chrome over the AppKit grid.
struct TerminalChrome {
    let model: TerminalSessionModel
    let actions: ChromeActions
}

/// "Exited with status {code} at {time}" with Copy output, Close and Restart (Mac).
struct TerminalFooterHost: View {
    let chrome: TerminalChrome

    var body: some View {
        if let text = chrome.model.footerText {
            HStack(spacing: 12) {
                Image(systemName: "stop.circle")
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.callout)
                    .monospacedDigit()
                Spacer()
                Button("Copy output") { chrome.actions.copyOutput() }
                Button("Close") { chrome.actions.close() }
                Button("Restart") { chrome.actions.restart() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
            .accessibilityElement(children: .contain)
        }
    }
}

/// The connection capsule: glass, only while the link is not normal.
struct TerminalCapsuleHost: View {
    let chrome: TerminalChrome

    var body: some View {
        if let text = chrome.model.capsuleText {
            Label(text, systemImage: chrome.model.link == .reconnecting ? "arrow.triangle.2.circlepath"
                                                                       : "hourglass")
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: .capsule)
        }
    }
}
