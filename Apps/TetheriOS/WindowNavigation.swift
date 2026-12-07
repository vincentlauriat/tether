import Observation
import SwiftUI
import TetherClient
import TetherUI

/// One window's navigation and its open terminal (story 2.6). Each Stage Manager window has its own, so two windows
/// hold two sessions. The terminal lives here, above the size-class switch: when the window changes between the
/// split view and the stack (Slide Over, a narrow split, later a fold), its view is only moved, never detached and
/// attached again, so scrollback position, the input queue and the relaunch cache are kept.
@MainActor @Observable
final class WindowNavigation {
    /// The stack path (compact): at most the one open terminal. In the split view its first element is the session
    /// selected in the sidebar. Changing it opens or closes the terminal.
    var path: [SessionRoute] = [] {
        didSet { syncScreen() }
    }
    /// Split view: Settings is selected in the sidebar (no terminal open).
    var showsSettings = false
    /// Split view: the Inbox is selected in the sidebar (no terminal open).
    var showsInbox = false
    /// Compact width: the selected tab.
    var tab: MainTab = .sessions
    /// The Inbox's stack: at most the approval card on display (compact tab, or the split view's Inbox detail).
    var inboxPath: [ApprovalRoute] = []
    /// The approval card as a sheet (Review on a session row, or the terminal's banner): the terminal stays put.
    var reviewSheet: ApprovalRoute?
    /// The open terminal of `selected`, kept across layout changes.
    private(set) var screen: TerminalScreenState?
    @ObservationIgnored private var screenRoute: SessionRoute?
    /// The owner left the terminal (Back, another session, Settings): nothing to restore on the next launch.
    @ObservationIgnored var onTerminalClosed: (() -> Void)?
    /// What the window shows now (read by the DEBUG window state).
    @ObservationIgnored var shownLayout = WindowLayout(shell: .stack)
    /// The device's hinge (story 2.7, iPhone Duo): `nil` on every device without one and on iOS 27.0.
    var hinge: HingeReading?
    /// The size of the screen the window is on, in the interface orientation (the fold's axis comes from it).
    var screenSize: CGSize?
    /// The layout the window shows, held while the hinge moves (a passing tent is ignored).
    let settledLayout = SettledWindowLayout()
    #if DEBUG
    /// DEBUG e2e: overrides the size class the shell sees (`DebugWindow`); on iPhone Duo `regular` stands for the
    /// inner display and `compact` for the outer one.
    var forcedWidth: WidthClass?
    /// DEBUG e2e: overrides the hinge (`.some(nil)`: no hinge) and the fold axis; the simulator cannot fold.
    var forcedHinge: HingeReading??
    var forcedFold: FoldAxis?
    #endif

    var selected: SessionRoute? { path.first }

    func select(_ route: SessionRoute) {
        showsSettings = false
        showsInbox = false
        inboxPath = []
        tab = .sessions
        if path != [route] { path = [route] }
    }

    func selectSettings() {
        showsSettings = true
        showsInbox = false
        if !path.isEmpty { path = [] }
    }

    private var isSplit: Bool { shownLayout.shell == .split && !shownLayout.tabletop && !shownLayout.tent }

    /// ⌘I, the sidebar's Inbox or the Inbox tab.
    func openInbox() {
        inboxPath = []
        if isSplit {
            showsSettings = false
            showsInbox = true
            if !path.isEmpty { path = [] }
        } else {
            tab = .inbox
        }
    }

    /// One approval's card in the Inbox (⌘⇧A, an Inbox row).
    func openApproval(_ route: ApprovalRoute) {
        openInbox()
        inboxPath = [route]
    }

    /// Review on a row or the banner: the card as a sheet over whatever the window shows.
    func review(_ route: ApprovalRoute) {
        reviewSheet = route
    }

    /// The window's terminal follows `path`: a new route opens a new screen, a route gone closes it (Detach).
    private func syncScreen() {
        let wanted = path.first
        guard wanted != screenRoute else { return }
        if let screen {
            screen.close()
            self.screen = nil
            screenRoute = nil
            onTerminalClosed?()
        }
        if let wanted {
            screen = TerminalScreenState()
            screenRoute = wanted
        }
    }

    // MARK: - Hardware-keyboard shortcuts (EXPERIENCE.md, terminal interaction)

    /// The sessions as the sidebar lists them, host by host.
    static func order(_ hosts: PairedHostsModel) -> [SessionRoute] {
        hosts.rows.flatMap { row in
            (hosts.link(row.id)?.sessions ?? []).map { SessionRoute(hostID: row.id, session: $0) }
        }
    }

    func perform(_ command: WindowCommand, hosts: PairedHostsModel) {
        switch command {
        case .session(let number):
            if let route = SessionOrder.numbered(number, in: Self.order(hosts)) { select(route) }
        case .previous, .next:
            let offset = command == .next ? 1 : -1
            if let route = SessionOrder.neighbor(of: selected, offset: offset, in: Self.order(hosts)) { select(route) }
        case .fontBigger: screen?.changeFont(TerminalFontSize.bigger)
        case .fontSmaller: screen?.changeFont(TerminalFontSize.smaller)
        case .fontReset: screen?.changeFont { _ in TerminalFontSize.phoneDefault }
        case .clear: screen?.surface?.clearLocalView()
        case .escape: screen?.surface?.send(key: .escape)
        case .inbox: openInbox()
        case .oldestApproval:
            if let oldest = hosts.inbox(now: Date()).oldest {
                openApproval(ApprovalRoute(hostID: oldest.hostID, requestID: oldest.id))
            }
        }
    }

    /// The commands that act on the open terminal are off while none is open.
    var hasTerminal: Bool { screen?.terminal != nil }

    /// The window was closed (Stage Manager): its terminal detaches; the session keeps running.
    isolated deinit {
        screen?.close()
    }
}

/// The compact-width tabs (EXPERIENCE.md, iPhone): Sessions, Inbox, Settings.
enum MainTab: Hashable {
    case sessions, inbox, settings
}

/// What a shortcut asks of the focused window.
enum WindowCommand: Equatable {
    /// ⌘1 to ⌘9.
    case session(Int)
    /// ⌘[ and ⌘].
    case previous, next
    /// ⌘+, ⌘− and ⌘0.
    case fontBigger, fontSmaller, fontReset
    /// ⌘K: clears the local view only.
    case clear
    /// ⌘.: Esc for keyboards without one.
    case escape
    /// ⌘I: the Inbox.
    case inbox
    /// ⌘⇧A: the oldest pending approval's card.
    case oldestApproval

    /// The DEBUG command file's words (e2e), e.g. `session 2`, `next`, `font+`.
    init?(debugName: String) {
        let words = debugName.split(separator: " ")
        switch words.first {
        case "session": guard words.count == 2, let n = Int(words[1]) else { return nil }; self = .session(n)
        case "previous": self = .previous
        case "next": self = .next
        case "font+": self = .fontBigger
        case "font-": self = .fontSmaller
        case "font0": self = .fontReset
        case "clear": self = .clear
        case "escape": self = .escape
        case "inbox": self = .inbox
        case "oldest-approval": self = .oldestApproval
        default: return nil
        }
    }
}

extension FocusedValues {
    /// The key window's navigation, for the app's `Commands`.
    @Entry var tetherWindow: WindowNavigation?
}

/// The app shortcuts as menu commands: they show in the ⌘-hold overlay and act on the focused window. Every other
/// key goes to the terminal (SwiftTerm leaves ⌘ chords to the responder chain; ⌘C and ⌘V are its copy and the
/// surface's paste).
struct TetherCommands: Commands {
    let app: AppModel
    @FocusedValue(\.tetherWindow) private var window

    var body: some Commands {
        CommandMenu("Session") {
            ForEach(1...9, id: \.self) { number in
                Button("Session \(number)") { run(.session(number)) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
            }
            Divider()
            Button("Previous Session") { run(.previous) }.keyboardShortcut("[", modifiers: .command)
            Button("Next Session") { run(.next) }.keyboardShortcut("]", modifiers: .command)
            Divider()
            Button("Inbox") { run(.inbox) }
                .keyboardShortcut("i", modifiers: .command)
            Button("Open Oldest Approval") { run(.oldestApproval) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled((app.hosts?.inbox(now: Date()).badge ?? 0) == 0)
        }
        CommandMenu("Terminal") {
            Button("Bigger") { run(.fontBigger) }.keyboardShortcut("+", modifiers: .command)
                .disabled(window?.hasTerminal != true)
            Button("Smaller") { run(.fontSmaller) }.keyboardShortcut("-", modifiers: .command)
                .disabled(window?.hasTerminal != true)
            Button("Actual Size") { run(.fontReset) }.keyboardShortcut("0", modifiers: .command)
                .disabled(window?.hasTerminal != true)
            Divider()
            Button("Clear View") { run(.clear) }.keyboardShortcut("k", modifiers: .command)
                .disabled(window?.hasTerminal != true)
            Button("Send Esc") { run(.escape) }.keyboardShortcut(".", modifiers: .command)
                .disabled(window?.hasTerminal != true)
        }
    }

    private func run(_ command: WindowCommand) {
        guard let window, let hosts = app.hosts else { return }
        window.perform(command, hosts: hosts)
    }
}
