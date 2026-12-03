import AppKit
import SwiftUI
import TetherUI

/// The pairing code panel window (UJ-4 step 1; DESIGN.md pairing-code-panel). Closing it — Esc, Cancel or the
/// close button — invalidates the code at once.
@MainActor
final class PairingWindowController: NSWindowController, NSWindowDelegate {
    let model: PairingPanelModel
    var onClose: (@MainActor () -> Void)?

    init(model: PairingPanelModel) {
        self.model = model
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 460),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Pair a Device"
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: PairingPanelView(model: model) { [weak self] in
            self?.close()
        })
        window.center()
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [model] _ in
            MainActor.assumeIsolated { model.appWillTerminate() }
        }
        Task { await model.open() }
    }

    private var terminateObserver: (any NSObjectProtocol)?

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func windowWillClose(_ notification: Notification) {
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
        terminateObserver = nil
        let model = model
        Task { await model.cancel() }
        onClose?()
    }
}

/// The QR code with its 5-minute countdown; it re-issues on expiry (PairingPanelModel).
struct PairingPanelView: View {
    let model: PairingPanelModel
    let dismiss: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("Scan this code with Tether on your iPhone or iPad.")
                .font(.callout)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            content
                .frame(width: 264, height: 264)
            if case .paired = model.phase {
                Button("Done", action: dismiss)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", role: .cancel, action: dismiss)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle, .issuing:
            ProgressView("Creating a pairing code…")
        case .showing(let code):
            VStack(spacing: 10) {
                if let image = PairingQRCode.image(for: code.uri, moduleSize: 6) {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 232, height: 232)
                        .accessibilityLabel("Pairing QR code")
                }
                Label("Expires in \(model.countdown)", systemImage: "timer")
                    .font(.system(.callout, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if model.canCopyLink {
                    // UXQ-3: for a device that cannot scan (camera denied); the link is the QR's content.
                    Button(model.linkCopied ? "Copied — paste it in Tether on your device" : "Copy Pairing Link",
                           systemImage: model.linkCopied ? "checkmark" : "doc.on.doc") {
                        model.copyLink()
                    }
                    .buttonStyle(.link)
                    .font(.callout)
                    .accessibilityLabel(model.linkCopied ? "Pairing link copied" : "Copy pairing link")
                }
            }
        case .paired(let device):
            ContentUnavailableView {
                Label(PairingPanelModel.pairedText(device), systemImage: "checkmark.circle.fill")
                    .lineLimit(2)
                    .truncationMode(.middle)
            } description: {
                Text(PairingPanelModel.notYoursText)
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("No pairing code", systemImage: "qrcode")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { Task { await model.open() } }
            }
        }
    }
}

/// The general pasteboard for Copy Pairing Link. The link carries the one-time code: it is marked concealed and
/// transient (nspasteboard.org) so clipboard history managers skip it, and `PairingPanelModel` clears it once its
/// code is gone, unless the owner copied something else since.
@MainActor
final class GeneralPasteboardLinkClipboard: PairingLinkClipboard {
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    func write(_ link: String) -> Int {
        pasteboard.clearContents()
        pasteboard.setString(link, forType: .string)
        pasteboard.setData(Data(), forType: Self.concealed)
        pasteboard.setData(Data(), forType: Self.transient)
        return pasteboard.changeCount
    }

    func clear(ifUnchangedSince token: Int) {
        guard pasteboard.changeCount == token else { return }
        pasteboard.clearContents()
    }
}
