import AppKit
import SwiftUI
import TetherUI

/// Add Host (⌘⇧N): paste the `tether://pair` link that `tetherd pair` (or Copy Pairing Link on a Tether Mac) gives,
/// then Pair. The link is single-use and secret: it is never logged, and the field is emptied once it is sent.
struct AddHostView: View {
    let app: RemoteAppModel
    let pairing: DevicePairingModel
    @State private var link = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Host")
                .font(.title3.weight(.semibold))
            switch pairing.phase {
            case .pairing:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Pairing…")
                }
            case .paired(let host):
                Label(DevicePairingModel.pairedText(host), systemImage: "checkmark.circle.fill")
                HStack {
                    Spacer()
                    Button("Continue") { Task { await app.finishPairing() } }
                        .keyboardShortcut(.defaultAction)
                }
            case .failed(let sentence):
                Label(sentence, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel") { app.cancelAddHost() }
                        .keyboardShortcut(.cancelAction)
                    Button("Try again") { pairing.reset() }
                        .keyboardShortcut(.defaultAction)
                }
            case .welcome, .scanning, .cameraDenied:
                entry
            }
        }
        .padding(24)
        .frame(width: 480)
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("On the host, run tetherd pair (or click Copy Pairing Link on a Mac running Tether), then paste the link here.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("tether://pair?…", text: $link)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                    .onSubmit(pair)
                Button("Paste") {
                    link = NSPasteboard.general.string(forType: .string) ?? ""
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { app.cancelAddHost() }
                    .keyboardShortcut(.cancelAction)
                Button("Pair", action: pair)
                    .keyboardShortcut(.defaultAction)
                    .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func pair() {
        let text = link
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        link = ""
        Task { await pairing.scanned(text) }
    }
}
