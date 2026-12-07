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
    /// Owned by the window (story 2.6), so a layout swap keeps the terminal attached.
    let screen: TerminalScreenState
    let navigation: WindowNavigation
    /// iPhone Duo half open, held laptop-style (story 2.7): the terminal above the hinge, the keyboard area below.
    var tabletop = false
    /// iPhone Duo tent (outer display, landscape, folded into an A): the terminal alone to watch, no keyboard, no bars.
    var tent = false
    @Environment(\.colorScheme) private var colorScheme
    /// Restart from the exited footer failed (folder or command gone, host unreachable).
    @State private var restartFailure: String?
    @State private var restarting = false

    var body: some View {
        Group {
            if let terminal = screen.terminal, tabletop {
                TabletopLayout(title: terminal.title, terminal: content(terminal),
                               bar: screen.hardwareKeyboard ? nil : screen.inlineBar,
                               showKeyboard: { screen.surface?.setKeyboardVisible(true) },
                               close: { navigation.path = [] })
            } else if let terminal = screen.terminal {
                content(terminal)
            } else {
                Color(uiColor: .systemBackground)
            }
        }
        .navigationTitle(screen.terminal?.title ?? route.session.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(tabletop || tent ? .hidden : .automatic, for: .navigationBar)
        .statusBarHidden(tent)
        .onAppear {
            screen.open(link: link, session: route.session, dark: colorScheme == .dark,
                        cached: app.takeCachedScreen(for: route), keyboard: !tent)
        }
        .onChange(of: tabletop, initial: true) { _, tabletop in screen.inlineAccessory = tabletop }
        .onChange(of: tent) { _, tent in screen.surface?.setKeyboardVisible(!tent && screen.terminal?.exit == nil) }
        // Back, another session or Settings closes it through the window's navigation, not on disappear: the split
        // view and the stack swap views without closing the terminal.
        .onChange(of: colorScheme) { _, scheme in screen.surface?.theme = .forAppearance(dark: scheme == .dark) }
        .onChange(of: app.optionAsMeta, initial: true) { _, on in screen.surface?.optionAsMeta = on }
        #if DEBUG
        .onChange(of: screen.terminal?.link, initial: true) { _, link in
            if link == .live { DebugTerminal.runIfRequested(app, surface: screen.surface, terminal: screen.terminal) }
        }
        #endif
    }

    private func content(_ terminal: TerminalSessionModel) -> some View {
        // The host view: the grid, letter-boxed and scaled down while another device owns the size (AD-8).
        TerminalCanvas(view: screen.surface?.hostView, placement: screen.placement)
            .background(Color(uiColor: screen.backgroundColor))
            // The last cached screen shows dimmed until the link is live (EXPERIENCE.md, Connecting).
            .opacity(terminal.showsCachedScreen ? 0.5 : 1)
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if let text = terminal.capsuleText {
                        capsule(terminal, text: text)
                    }
                    // The session's pending approval (EXPERIENCE.md, iPad; also on iPhone): Review opens the card.
                    if let card = link.pendingApproval(for: route.session.sessionID) {
                        ApprovalBanner(model: card) {
                            navigation.review(ApprovalRoute(hostID: link.hostID, requestID: card.id))
                        }
                    }
                }
                .padding(.top, 8).padding(.horizontal, 12)
            }
            .overlay(alignment: .bottom) {
                if terminal.newOutputBelow {
                    NewOutputPill { terminal.jumpToLive() }.padding(.bottom, 12)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let footer = terminal.footerText {
                    ExitedFooter(text: footer, copy: { UIPasteboard.general.string = terminal.outputText() },
                                 close: { navigation.path = [] },
                                 restart: canRestart ? { restart() } : nil)
                }
            }
            .sessionCommandFailureAlert($restartFailure)
            .sheet(isPresented: Binding(get: { terminal.pendingPaste != nil },
                                        set: { if !$0 { terminal.cancelPaste() } })) {
                if let paste = terminal.pendingPaste {
                    PasteConfirmation(paste: paste, session: terminal.title,
                                      confirm: { terminal.confirmPaste() }, cancel: { terminal.cancelPaste() })
                }
            }
    }
}

extension TerminalScreen {
    /// Restart from the exited footer: the session has ended, so it runs again at once and the screen follows it.
    /// Not while a restart is under way, nor once the host has dropped the session (another device removed it).
    private var canRestart: Bool {
        link.canRestartSessions && !restarting && link.session(route.session.sessionID) != nil
    }

    private func restart() {
        guard let session = link.session(route.session.sessionID), !restarting else { return }
        restarting = true
        Task {
            restartFailure = await SessionCommand.restart(session).run(on: link, navigation: navigation, follow: true)
            restarting = false
        }
    }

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
    /// The canvas that holds the terminal view while layouts change (story 2.7).
    @ObservationIgnored let placement = CanvasPlacement()
    @ObservationIgnored private let keyboard = TerminalKeyboardModel()
    @ObservationIgnored private var accessory: AccessoryBarView?
    /// Tabletop: iOS lifts a keyboard's accessory above the hinge, far from the keys, so the bar is drawn by the
    /// layout right above the keys instead (a second view on the same keyboard model).
    var inlineAccessory = false {
        didSet { if inlineAccessory != oldValue { updateAccessory() } }
    }
    private(set) var hardwareKeyboard = false
    @ObservationIgnored private(set) lazy var inlineBar = AccessoryBarView(model: keyboard)
    @ObservationIgnored private var keyboardObservers: [any NSObjectProtocol] = []

    var backgroundColor: UIColor {
        let rgb = surface?.theme.background ?? TerminalTheme.day.background
        return UIColor(red: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255, blue: CGFloat(rgb.blue) / 255,
                       alpha: 1)
    }

    /// `keyboard`: raise the software keyboard (not in the tent posture, which only watches).
    func open(link: RemoteHostLink, session: SessionInfo, dark: Bool, cached: TerminalScreenCache? = nil,
              keyboard showKeyboard: Bool = true) {
        if let terminal {
            // The same terminal shown again (a layout swap re-parents its view): still attached; the moved view lost
            // first responder, so take the keys back.
            terminal.open()
            surface?.setKeyboardVisible(showKeyboard && terminal.exit == nil)
            return
        }
        // The font size the owner pinched to on this device (DESIGN.md: independent of Dynamic Type).
        let fontPreference = TerminalFontPreference()
        let surface = SwiftTermSurface(fontSize: fontPreference.size)
        surface.theme = .forAppearance(dark: dark)
        surface.optionAsMeta = TerminalOptionAsMetaPreference().isOn
        surface.onFontSizeCommitted = { fontPreference.save($0) }
        // OSC 52 from the host lands on this device's clipboard; the text is never logged.
        surface.onClipboardCopy = { text in
            UIPasteboard.general.string = text
            #if DEBUG
            DebugClipboard.recordWrite(text)
            #endif
        }
        keyboard.bind(surface)
        let accessory = AccessoryBarView(model: keyboard)
        self.surface = surface
        self.accessory = accessory
        let terminal = link.terminal(for: session, surface: surface, cached: cached)
        // A fold, an unfold or a posture change resizes the view several times: one `Resize` once it settles (2.7).
        terminal.resizeSettle = Self.resizeSettle
        // Over the queue cap, or the host offline: the keystroke is refused with a warning haptic.
        let haptics = UINotificationFeedbackGenerator()
        terminal.onInputRefused = { haptics.notificationOccurred(.warning) }
        #if DEBUG
        DebugTranscript.record(terminal, hostID: link.hostID)
        DebugSize.watch(terminal, surface: surface)
        #endif
        surface.accessibilityReader = terminal
        self.terminal = terminal
        terminal.open()
        watchHardwareKeyboard()
        if showKeyboard, terminal.exit == nil { surface.setKeyboardVisible(true) }
    }

    static let resizeSettle: Duration = .milliseconds(300)

    func close() {
        terminal?.close()
        surface?.setKeyboardVisible(false)
    }

    /// ⌘+ ⌘− ⌘0: the new size applies at once (the grid reflows) and is kept for this device, like a pinch.
    func changeFont(_ change: (Double) -> Double) {
        guard let surface else { return }
        let size = TerminalFontSize.clamped(change(surface.fontSize))
        surface.fontSize = size
        TerminalFontPreference().save(size)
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
        // A display swap (fold, unfold) hides the software keyboard and raises it again after the resize settle:
        // the size waits for it, so the PTY does not get the keyboard-less grid and then the old one back (2.7).
        keyboardObservers.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil,
                                                    queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.terminal?.holdResize(for: Self.keyboardReturnHold) }
        })
        keyboardObservers.append(center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil,
                                                    queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.terminal?.releaseResizeHold() }
        })
    }

    /// How long a size waits for the software keyboard to come back; a keyboard put away for good costs this once.
    static let keyboardReturnHold: Duration = .seconds(1)

    private func updateAccessory() {
        hardwareKeyboard = GCKeyboard.coalesced != nil
        surface?.inputAccessory = hardwareKeyboard || inlineAccessory ? nil : accessory
    }

    isolated deinit {
        for observer in keyboardObservers { NotificationCenter.default.removeObserver(observer) }
    }
}

/// Tabletop posture (story 2.7, EXPERIENCE.md#iphone-duo): the window is split at the hinge, which runs across the
/// middle of the whole window. The terminal fills the top half and nothing else draws there; the bottom half is the
/// keyboard and its accessory bar, raised on entry. On the device the keyboard rises a little above the hinge
/// (547 pt of 951 measured), so the terminal stops above the keyboard rather than slide under it. With the keyboard
/// down, the bottom half offers the session name, Keyboard and Sessions.
struct TabletopLayout<Terminal: View>: View {
    /// Points kept clear on each side of the fold.
    static var foldClearance: CGFloat { 12 }
    static var keyboardInsetThreshold: CGFloat { 120 }
    /// Where the keys start below the hinge with the keyboard up. Measured on the iPhone Duo, iOS 27.3 (2026-12-07):
    /// keys at 555 pt of a 951 pt window, hinge at 475.5, while the declared keyboard frame starts at 456.
    static var keysBelowHinge: CGFloat { 80 }

    /// The bar's top, in the layout's coordinates (`fold` is the hinge there): its bottom edge on the keys.
    static func barTop(fold: CGFloat) -> CGFloat {
        fold + keysBelowHinge - AccessoryBarView.height
    }

    let title: String
    let terminal: Terminal
    /// The accessory bar, drawn here on the keys (bottom screen); `nil` with a hardware keyboard.
    let bar: UIView?
    let showKeyboard: () -> Void
    let close: () -> Void

    var body: some View {
        GeometryReader { proxy in
            // The whole window, safe areas and the keyboard included: the hinge sits at its middle.
            let window = proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
            let fold = window / 2 - proxy.safeAreaInsets.top
            // The keyboard's frame starts at its keys, below the hinge: it covers far more than the home indicator.
            let keyboardUp = proxy.safeAreaInsets.bottom > Self.keyboardInsetThreshold
            let top = max(0, min(fold - Self.foldClearance, proxy.size.height))
            // One terminal in every branch: re-hosting it would drop the keyboard. The terminal keeps the top screen;
            // the bar sits on the keys, on the bottom screen, below the keyboard frame iOS declares (it starts above
            // the hinge, but the keyboard is transparent there and the app draws through it).
            VStack(spacing: 0) {
                terminal
                    .frame(height: top)
                if keyboardUp {
                    Spacer(minLength: 0)
                } else {
                    Color.clear.frame(height: Self.foldClearance * 2)
                    VStack(spacing: 12) {
                        Text(title).font(.headline).lineLimit(1)
                        HStack(spacing: 12) {
                            Button("Sessions", systemImage: "chevron.backward", action: close).buttonStyle(.bordered)
                            Button("Keyboard", systemImage: "keyboard", action: showKeyboard)
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.bar)
                }
            }
            .overlay(alignment: .topLeading) {
                if keyboardUp, let bar {
                    InlineAccessoryBar(view: bar)
                        .frame(width: proxy.size.width, height: AccessoryBarView.height)
                        .offset(y: Self.barTop(fold: fold))
                }
            }
        }
        // Entering tabletop: the keyboard and its bar take the bottom half once the terminal view is in the window.
        .task {
            try? await Task.sleep(for: .milliseconds(350))
            showKeyboard()
        }
    }
}

/// The accessory bar inside the tabletop layout.
struct InlineAccessoryBar: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// Hosts the surface's UIKit view; the grid follows the view's size (rotation, keyboard), and the model sends it.
/// One terminal can have several canvases for a moment: a layout change (split view ↔ stack, a fold, tabletop) builds
/// the new one before the old one goes, and a quick burst of changes can bring an earlier one back. The placement
/// keeps the view in the newest canvas that is on screen, and moves it whenever a canvas enters or leaves a window.
struct TerminalCanvas: UIViewRepresentable {
    let view: UIView?
    let placement: CanvasPlacement

    func makeUIView(context: Context) -> CanvasContainer {
        let container = CanvasContainer()
        container.isOpaque = true
        // The pinch preview scales the terminal view; it never draws over the chrome.
        container.clipsToBounds = true
        container.placement = placement
        placement.register(container)
        placement.place(view)
        return container
    }

    func updateUIView(_ container: CanvasContainer, context: Context) {
        placement.place(view)
    }
}

/// A canvas's container: tells the placement when it enters or leaves a window.
final class CanvasContainer: UIView {
    weak var placement: CanvasPlacement?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        placement?.place(nil)
    }
}

/// Which canvas holds the terminal view (see `TerminalCanvas`).
@MainActor
final class CanvasPlacement {
    private var containers: [Weak] = []
    private weak var view: UIView?
    /// Had the keys when it moved into a canvas not yet on screen: takes them back once it is.
    private weak var pendingResponder: UIView?

    private struct Weak { weak var container: CanvasContainer? }

    func register(_ container: CanvasContainer) {
        containers.removeAll { $0.container == nil || $0.container === container }
        containers.append(Weak(container: container))
    }

    /// Puts `view` (or the last one placed) in the newest canvas on screen, else the newest canvas.
    func place(_ view: UIView?) {
        if let view { self.view = view }
        guard let view = self.view else { return }
        containers.removeAll { $0.container == nil }
        let live = containers.compactMap(\.container)
        guard let target = live.last(where: { $0.window != nil }) ?? live.last else { return }
        guard view.superview !== target else {
            if target.window != nil, let pending = pendingResponder {
                pendingResponder = nil
                pending.becomeFirstResponder()
            }
            return
        }
        // Leaving a window resigns first responder and the keyboard would slide out and back, resizing the grid
        // twice; taking it again in the same turn keeps the keyboard where it is.
        let responder = Self.firstResponder(in: view)
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        target.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: target.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: target.trailingAnchor),
            view.topAnchor.constraint(equalTo: target.topAnchor),
            view.bottomAnchor.constraint(equalTo: target.bottomAnchor),
        ])
        if let responder {
            if target.window != nil { responder.becomeFirstResponder() } else { pendingResponder = responder }
        }
    }

    private static func firstResponder(in view: UIView) -> UIView? {
        if view.isFirstResponder { return view }
        for subview in view.subviews {
            if let found = firstResponder(in: subview) { return found }
        }
        return nil
    }
}

/// "↓ New output": the owner scrolled up while output arrived; a tap jumps back to live (EXPERIENCE.md, terminal
/// interaction).
struct NewOutputPill: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("New output", systemImage: "arrow.down")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel("New output. Jump to live")
    }
}

/// Pasting more than 5 lines asks first, with a preview (EXPERIENCE.md, clipboard and input): in a shell each line
/// runs as a command.
struct PasteConfirmation: View {
    let paste: PasteText
    let session: String
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("Paste \(paste.lineCount) lines into \(session)? Each line may run as a command.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(paste.preview)
                            .font(.system(.footnote, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        if paste.linesBeyondPreview > 0 {
                            Text("…and \(paste.linesBeyondPreview) more \(paste.linesBeyondPreview == 1 ? "line" : "lines")")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                }
                .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("Paste \(paste.lineCount) lines?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                ToolbarItem(placement: .confirmationAction) { Button("Paste", action: confirm) }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// "Exited with status {code} at {time}", Copy output, Close and, when the host accepts it, Restart
/// (EXPERIENCE.md, empty and error states).
struct ExitedFooter: View {
    let text: String
    let copy: () -> Void
    let close: () -> Void
    var restart: (() -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            Text(text).font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Copy output", systemImage: "doc.on.doc", action: copy).buttonStyle(.bordered)
                if let restart {
                    Button("Restart", systemImage: "arrow.clockwise", action: restart).buttonStyle(.bordered)
                }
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

    static let height: CGFloat = 52

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: Self.height) }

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
