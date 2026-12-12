import AppKit
import Observation
import SwiftUI
import TetherCore
import TetherUI

/// One pane's terminal (epic-remote-mac-client story 3): one surface and one `TerminalSessionModel` for the session
/// the pane shows. Showing another session closes this one (`Detach`; the session keeps running on its host) and opens
/// the new one on the same host link, so a resume carries it like any other terminal (TSP resume, nothing lost or
/// repeated). A pane whose session is not known yet (its host is not live and the cache does not have it) waits.
@MainActor @Observable
final class RemotePaneState {
    private(set) var key: PaneSessionKey?
    private(set) var route: SessionRoute?
    private(set) var model: TerminalSessionModel?

    /// Shows `key`'s terminal; the same session keeps its terminal. `hint` is the record a Restart or New Session
    /// returned, used while the host has not listed the session yet.
    func show(_ key: PaneSessionKey?, hosts: PairedHostsModel, hint: SessionInfo? = nil) {
        if key != self.key {
            close()
            self.key = key
        }
        guard let key, model == nil, let link = hosts.link(key.hostID),
              let session = link.session(key.sessionID) ?? hint else { return }
        let surface = SwiftTermSurface()
        surface.optionAsMeta = TerminalOptionAsMetaPreference().isOn
        // OSC 52 from the host program lands on this Mac's clipboard.
        surface.onClipboardCopy = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        let model = link.terminal(for: session, surface: surface)
        model.open()
        route = SessionRoute(hostID: key.hostID, session: session)
        self.model = model
    }

    /// The pane closed or shows something else: its terminal detaches (the session keeps running).
    func close() {
        model?.close()
        model = nil
        route = nil
        key = nil
    }
}

/// A pane's terminal: the opaque grid, the connection capsule over its top edge, and the exited footer (DESIGN.md
/// terminal-canvas, connection-capsule; EXPERIENCE.md, empty and error states). While the session needs the owner and
/// he has not looked, an approval-orange ring frames the pane (story 2); focus clears it. Only the window's focused
/// pane takes the keys.
struct RemoteTerminalPane: View {
    let model: TerminalSessionModel
    let link: RemoteHostLink
    /// The session has an unread attention item.
    let ringed: Bool
    /// The window's focused pane: it holds the keys and owns the size.
    let isFocused: Bool
    let retry: () -> Void
    /// The focused pane took the keys, or its window became key: the session is read.
    let onActivity: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Focusing counts as activity (AD-8): the pane takes the size back from another device, as a key
            // TetherMac window does. `focused()` does nothing until the link is live.
            TerminalCanvas(surface: model.surface, isFocused: isFocused, onFocus: {
                model.focused()
                onActivity()
            })
                .overlay {
                    // The host no longer holds this ended session's output: say so instead of a blank grid.
                    if let text = model.unavailableOutputText {
                        ContentUnavailableView(text, systemImage: "clock.badge.xmark")
                            .background(.background)
                    }
                }
            if let footer = model.footerText {
                HStack(spacing: 12) {
                    Image(systemName: "stop.circle")
                        .foregroundStyle(.secondary)
                    Text(footer)
                        .font(.callout)
                        .monospacedDigit()
                    Spacer()
                    Button("Copy output") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.outputText(), forType: .string)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
                .accessibilityElement(children: .contain)
            }
        }
        .overlay(alignment: .top) {
            if let text = model.capsuleText {
                capsule(text: text)
                    .padding(.top, 8)
            }
        }
        .overlay {
            if ringed { AttentionRing() }
        }
        .animation(.easeInOut(duration: 0.2), value: ringed)
        .onChange(of: model.link) { _, link in
            if link == .live, isFocused { model.focused() }
        }
    }

    /// Connecting, Reconnecting with the queue and Cancel, asleep or offline with Retry, Resumed.
    @ViewBuilder private func capsule(text: String) -> some View {
        switch model.link {
        case .connecting:
            ConnectionCapsule(text: link.connectingText, detail: model.queuedText,
                              action: model.queuedText == nil ? nil : ("Cancel", { model.cancelQueue() }))
        case .reconnecting:
            ConnectionCapsule(text: text, symbol: "arrow.triangle.2.circlepath", detail: model.queuedText,
                              action: model.queuedText == nil ? nil : ("Cancel", { model.cancelQueue() }))
        case .offline:
            ConnectionCapsule(text: text, symbol: "moon.zzz", action: ("Retry", retry))
        case .live:
            ConnectionCapsule(text: text, symbol: "checkmark.circle", plain: true)
        }
    }
}

/// The approval-orange ring around a pane whose session needs the owner (DESIGN.md: the one attention colour). It
/// never takes a click: the grid under it does.
struct AttentionRing: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(SessionStatus.Tone.approval.color, lineWidth: 3)
            .allowsHitTesting(false)
            .accessibilityLabel("Needs you")
    }
}

/// Hosts the surface's AppKit view in SwiftUI. The grid follows the pane's size (the surface reports its fitting size
/// and the model sends it to the host).
struct TerminalCanvas: NSViewRepresentable {
    let surface: any TerminalSurface
    /// The pane is its window's focused pane.
    let isFocused: Bool
    /// The focused canvas took the keys, or its window became key.
    let onFocus: @MainActor () -> Void

    func makeNSView(context: Context) -> RemoteCanvasView {
        RemoteCanvasView(surface: surface, isFocused: isFocused, onFocus: onFocus)
    }

    func updateNSView(_ view: RemoteCanvasView, context: Context) {
        view.isFocused = isFocused
    }
}

/// An opaque canvas in the palette's background with the grid inset by 4 pt; it follows the system appearance
/// (Tether Day / Tether Night). Only the focused pane's canvas takes the keys: when it lands in a window, when the
/// focus moves to it, and when its window becomes key; a canvas that loses the focus gives the keys up.
@MainActor
final class RemoteCanvasView: NSView {
    static let inset: CGFloat = 4
    private let surface: any TerminalSurface
    private let onFocus: @MainActor () -> Void
    private var keyObserver: (any NSObjectProtocol)?
    var isFocused: Bool {
        didSet {
            guard isFocused != oldValue else { return }
            if isFocused {
                takeKeys()
            } else if let window, window.firstResponder === surface.view {
                window.makeFirstResponder(nil)
            }
        }
    }

    init(surface: any TerminalSurface, isFocused: Bool, onFocus: @escaping @MainActor () -> Void) {
        self.surface = surface
        self.isFocused = isFocused
        self.onFocus = onFocus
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
            grid.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.inset),
        ])
        applyTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
        guard let window else { return }
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isFocused else { return }
                self.onFocus()
            }
        }
        if isFocused { takeKeys() }
    }

    /// After a sidebar click the list still holds focus for this turn of the run loop: take it on the next one.
    private func takeKeys() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isFocused, let window = self.window else { return }
            if window.makeFirstResponder(self.surface.view) { self.onFocus() }
        }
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
