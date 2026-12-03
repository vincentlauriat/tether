import SwiftUI
import TetherClient
import TetherUI
import UIKit

/// UJ-4 on the device: welcome, scanner, progress, "Paired with {host}", or one plain sentence.
struct PairingFlowView: View {
    let model: DevicePairingModel
    var onCancel: (() -> Void)?
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .welcome:
                    welcome
                case .scanning:
                    QRScannerView { text in Task { await model.scanned(text) } }
                        .ignoresSafeArea(edges: .bottom)
                        .overlay(alignment: .bottom) {
                            Text("Point the camera at the code in Settings → Devices on your Mac.")
                                .font(.footnote).padding(12)
                                .background(.regularMaterial, in: .capsule).padding(.bottom, 32)
                        }
                case .cameraDenied:
                    message(symbol: "camera.fill", text: DevicePairingModel.cameraDeniedText) {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        pasteLink
                    }
                case .pairing:
                    ProgressView("Pairing with your Mac…")
                case .paired(let host):
                    message(symbol: "checkmark.circle.fill", text: DevicePairingModel.pairedText(host)) {
                        NotificationPrePrompt(push: PushCoordinator.shared)
                        Button("Continue", action: onDone).buttonStyle(.borderedProminent)
                    }
                case .failed(let sentence):
                    message(symbol: "exclamationmark.triangle.fill", text: sentence) {
                        Button("Try again") { model.reset() }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .toolbar {
                if let onCancel, model.phase != .pairing {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
                } else if model.phase == .scanning || model.phase == .cameraDenied {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.reset() } }
                }
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "link")
                .font(.system(size: 56, weight: .semibold))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(DevicePairingModel.title).font(.title.bold())
            Button {
                Task { await model.scanTapped() }
            } label: {
                Label(DevicePairingModel.scanButton, systemImage: "qrcode.viewfinder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            pasteLink
            Spacer()
            Text(DevicePairingModel.footnote)
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(32)
    }

    /// UXQ-3: the system Paste button (no paste prompt; it reads only when tapped). The text goes through the same
    /// parser and checks as a scanned code.
    private var pasteLink: some View {
        VStack(spacing: 8) {
            Text(DevicePairingModel.pasteHint)
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            PasteButton(payloadType: String.self) { strings in
                guard let text = strings.first else { return }
                Task { await model.scanned(text) }
            }
            .labelStyle(.titleAndIcon)
            .accessibilityHint("Pastes the pairing link copied on your Mac")
        }
    }

    private func message(symbol: String, text: String,
                         @ViewBuilder action: () -> some View) -> some View {
        VStack(spacing: 20) {
            Image(systemName: symbol).font(.system(size: 48)).foregroundStyle(.tint).accessibilityHidden(true)
            Text(text).font(.title3).multilineTextAlignment(.center)
            action()
        }
        .padding(32)
    }
}

/// UJ-4 step 4 (EXPERIENCE.md#permission-states, Notifications (iOS)): right after pairing, one line saying why, and
/// the system's question only when the owner taps Turn On Notifications. Hidden once he answered.
struct NotificationPrePrompt: View {
    let push: PushCoordinator

    var body: some View {
        // `unknown`: the system has not answered yet; asking is still the owner's tap.
        if push.permission == .notDetermined || push.permission == .unknown, !push.prePromptAnswered {
            VStack(spacing: 10) {
                Label(PushCoordinator.prePrompt, systemImage: "bell.badge")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                Button("Turn On Notifications") { Task { await push.requestPermission() } }
                    .buttonStyle(.bordered)
            }
            .padding(.vertical, 4)
        }
    }
}
