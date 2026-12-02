import GameController
import Observation
import SwiftUI
import TetherClient
import TetherCore
import TetherUI
import UIKit

/// The full-screen live terminal of one session (story 2.2): pushed on Sessions with the tab bar hidden; Back and
/// the left-edge swipe detach. Opaque grid, glass capsule while the link is not live, the exited footer, and the
/// accessory bar above the software keyboard.
struct TerminalScreen: View {
    let app: AppModel
    let link: RemoteHostLink
    let route: SessionRoute
    @State private var screen = TerminalScreenState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let terminal = screen.terminal {
                content(terminal)
            } else {
                Color(uiColor: .systemBackground)
            }
        }
        .navigationTitle(screen.terminal?.title ?? route.session.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            screen.open(link: link, session: route.session, dark: colorScheme == .dark,
                        cached: app.takeCachedScreen(for: route))
        }
        .onDisappear {
            screen.close()
            app.terminalClosed()
        }
        .onChange(of: colorScheme) { _, scheme in screen.surface?.theme = .forAppearance(dark: scheme == .dark) }
        #if DEBUG
        .onChange(of: screen.terminal?.link, initial: true) { _, link in
            if link == .live { DebugTerminal.typeIfRequested(app, into: screen.surface) }
        }
        #endif
    }

    private func content(_ terminal: TerminalSessionModel) -> some View {
        TerminalCanvas(view: screen.surface?.view)
            .background(Color(uiColor: screen.backgroundColor))
            // The last cached screen shows dimmed until the link is live (EXPERIENCE.md, Connecting).
            .opacity(terminal.showsCachedScreen ? 0.5 : 1)
            .overlay(alignment: .top) {
                if let text = terminal.capsuleText {
                    capsule(terminal, text: text).padding(.top, 8).padding(.horizontal, 12)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let footer = terminal.footerText {
                    ExitedFooter(text: footer, copy: { UIPasteboard.general.string = terminal.outputText() },
                                 close: { dismiss() })
                }
            }
    }
}

extension TerminalScreen {
    /// The connection capsule (EXPERIENCE.md, connection and resume): Connecting, Reconnecting with the queue and
    /// Cancel, asleep or offline with Retry, Resumed.
    @ViewBuilder fileprivate func capsule(_ terminal: TerminalSessionModel, text: String) -> some View {
        switch terminal.link {
        case .connecting:
            ConnectionCapsule(text: link.connectingText, detail: terminal.queuedText,
                              action: terminal.queuedText == nil ? nil : ("Cancel", { terminal.cancelQueue() }))
        case .reconnecting:
            ConnectionCapsule(text: text, symbol: "arrow.triangle.2.circlepath", detail: terminal.queuedText,
                              action: terminal.queuedText == nil ? nil : ("Cancel", { terminal.cancelQueue() }))
        case .offline:
            ConnectionCapsule(text: text, symbol: "moon.zzz", action: ("Retry", { app.hosts?.retry(link.hostID) }))
        case .live:
            ConnectionCapsule(text: text, symbol: "checkmark.circle", plain: true)
        }
    }
}

/// The terminal's lifetime on screen: surface, model, accessory bar and the hardware-keyboard watch.
@MainActor @Observable
final class TerminalScreenState {
    private(set) var terminal: TerminalSessionModel?
    @ObservationIgnored private(set) var surface: SwiftTermSurface?
    @ObservationIgnored private let keyboard = TerminalKeyboardModel()
    @ObservationIgnored private var accessory: AccessoryBarView?
    @ObservationIgnored private var keyboardObservers: [any NSObjectProtocol] = []

    var backgroundColor: UIColor {
        let rgb = surface?.theme.background ?? TerminalTheme.day.background
        return UIColor(red: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255, blue: CGFloat(rgb.blue) / 255,
                       alpha: 1)
    }

    func open(link: RemoteHostLink, session: SessionInfo, dark: Bool, cached: TerminalScreenCache? = nil) {
        if let terminal {
            terminal.open()
            return
        }
        let surface = SwiftTermSurface()
        surface.theme = .forAppearance(dark: dark)
        keyboard.bind(surface)
        let accessory = AccessoryBarView(model: keyboard)
        self.surface = surface
        self.accessory = accessory
        let terminal = link.terminal(for: session, surface: surface, cached: cached)
        // Over the queue cap, or the host offline: the keystroke is refused with a warning haptic.
        let haptics = UINotificationFeedbackGenerator()
        terminal.onInputRefused = { haptics.notificationOccurred(.warning) }
        #if DEBUG
        DebugTranscript.record(terminal, hostID: link.hostID)
        #endif
        self.terminal = terminal
        terminal.open()
        watchHardwareKeyboard()
        if terminal.exit == nil { surface.setKeyboardVisible(true) }
    }

    func close() {
        terminal?.close()
        surface?.setKeyboardVisible(false)
    }

    /// The bar is hidden while a hardware keyboard is attached (EXPERIENCE.md, accessory bar).
    private func watchHardwareKeyboard() {
        updateAccessory()
        guard keyboardObservers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            keyboardObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateAccessory() }
            })
        }
    }

    private func updateAccessory() {
        surface?.inputAccessory = GCKeyboard.coalesced == nil ? accessory : nil
    }

    isolated deinit {
        for observer in keyboardObservers { NotificationCenter.default.removeObserver(observer) }
    }
}

/// Hosts the surface's UIKit view; the grid follows the view's size (rotation, keyboard), and the model sends it.
struct TerminalCanvas: UIViewRepresentable {
    let view: UIView?

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.isOpaque = true
        attach(view, to: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        attach(view, to: container)
    }

    private func attach(_ view: UIView?, to container: UIView) {
        guard let view, view.superview !== container else { return }
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}

/// "Exited with status {code} at {time}", Copy output and Close (EXPERIENCE.md, empty and error states).
struct ExitedFooter: View {
    let text: String
    let copy: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text(text).font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Copy output", systemImage: "doc.on.doc", action: copy).buttonStyle(.bordered)
                Button("Close", action: close).buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(12)
        .background(.bar)
    }
}

/// The accessory bar (DESIGN.md `accessory-bar`): Esc, Ctrl and Tab fixed; ↑ ↓ ← →, Alt, `|`, `~`, `/`, `-` and
/// Paste scrolling; a dismiss key. Ctrl and Alt tint with the accent while armed or locked; arrows repeat while held.
final class AccessoryBarView: UIInputView {
    private let model: TerminalKeyboardModel
    private var buttons: [TerminalKeyboardModel.Key: UIButton] = [:]
    private var repeatTask: Task<Void, Never>?

    init(model: TerminalKeyboardModel) {
        self.model = model
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 52), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        build()
        observe()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 52) }

    private func build() {
        let leading = row(TerminalKeyboardModel.leading)
        let middle = row(TerminalKeyboardModel.middle)
        let trailing = row(TerminalKeyboardModel.trailing)
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        middle.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(middle)
        let bar = UIStackView(arrangedSubviews: [leading, scroll, trailing])
        bar.spacing = 6
        bar.alignment = .center
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
            bar.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            middle.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            middle.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            middle.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            middle.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            middle.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 44),
        ])
        refresh()
    }

    private func row(_ keys: [TerminalKeyboardModel.Key]) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: keys.map(button))
        stack.spacing = 6
        return stack
    }

    private func button(_ key: TerminalKeyboardModel.Key) -> UIButton {
        var configuration = UIButton.Configuration.glass()
        configuration.cornerStyle = .medium
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        if key == .dismiss {
            configuration.image = UIImage(systemName: "keyboard.chevron.compact.down")
        } else {
            var title = AttributedString(key.label)
            title.font = UIFont.monospacedSystemFont(ofSize: 15, weight: .medium)
            configuration.attributedTitle = title
        }
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.tapped(key)
        })
        button.accessibilityLabel = key.accessibilityLabel
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        if key.repeats {
            let press = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
            press.minimumPressDuration = Double(TerminalKeyboardModel.repeatDelay.components.attoseconds) / 1e18
            button.addGestureRecognizer(press)
            press.view?.tag = TerminalKeyboardModel.Key.allCases.firstIndex(of: key) ?? 0
        }
        buttons[key] = button
        return button
    }

    private func tapped(_ key: TerminalKeyboardModel.Key) {
        UIDevice.current.playInputClick()
        model.tap(key)
        refresh()
    }

    /// Long-pressed arrow: repeats every `repeatInterval` until released.
    @objc private func held(_ press: UILongPressGestureRecognizer) {
        guard let tag = press.view?.tag, TerminalKeyboardModel.Key.allCases.indices.contains(tag) else { return }
        let key = TerminalKeyboardModel.Key.allCases[tag]
        switch press.state {
        case .began:
            repeatTask?.cancel()
            repeatTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.model.tap(key)
                    try? await Task.sleep(for: TerminalKeyboardModel.repeatInterval)
                }
            }
        case .ended, .cancelled, .failed:
            repeatTask?.cancel()
            repeatTask = nil
        default:
            break
        }
    }

    private func refresh() {
        for (key, button) in buttons where key == .control || key == .alt {
            button.configuration?.baseForegroundColor = model.isActive(key) ? .tintColor : .label
            button.isSelected = model.isActive(key)
            button.accessibilityValue = model.isActive(key) ? "On" : "Off"
        }
    }

    /// Typing consumes a one-shot modifier: follow the model.
    private func observe() {
        withObservationTracking {
            _ = model.control
            _ = model.alt
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refresh()
                self?.observe()
            }
        }
    }
}

extension AccessoryBarView: UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
