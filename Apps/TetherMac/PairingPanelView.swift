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
        Task { await model.open() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func windowWillClose(_ notification: Notification) {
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
            Button("Cancel", role: .cancel, action: dismiss)
                .keyboardShortcut(.cancelAction)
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
