#if DEBUG
import CoreMotion
import SwiftUI
import TetherUI
import UIKit

/// Debug-only posture probe (iPhone Duo bug, 2026-12-03): shows what the shell sees — hinge, window, screen, size
/// classes, gravity, the layout it chose — and records it, labelled by the owner, to Documents/posture-probe.jsonl
/// so real readings per posture (folded, half-open, open landscape, open portrait, tent) can be pulled off the device.
@MainActor @Observable
final class PostureProbe {
    static let shared = PostureProbe()
    private(set) var gravity: (x: Double, y: Double, z: Double)?
    private(set) var recorded = 0
    /// Off unless asked for: launch once with `-TetherPostureProbe YES` (it then stays on until Hide).
    var visible: Bool {
        didSet {
            UserDefaults.standard.set(visible, forKey: Self.key)
            if visible { start() } else { stop() }
        }
    }
    private static let key = "TetherPostureProbe"
    private let motion = CMMotionManager()

    private init() {
        let asked = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[Self.key] != nil
        visible = UserDefaults.standard.bool(forKey: Self.key)
        if asked { UserDefaults.standard.set(visible, forKey: Self.key) }
        if visible { start() }
    }

    private func start() {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 0.2
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let g = data?.gravity else { return }
            MainActor.assumeIsolated { self?.gravity = (g.x, g.y, g.z) }
        }
    }

    private func stop() {
        motion.stopDeviceMotionUpdates()
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    static var fileURL: URL {
        URL.documentsDirectory.appending(path: "posture-probe.jsonl")
    }

    func record(_ label: String, _ snapshot: [String: String]) {
        var line = snapshot
        line["label"] = label
        line["time"] = ISO8601DateFormatter().string(from: .now)
        guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        let url = Self.fileURL
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data + Data("\n".utf8))
            try? handle.close()
        } else {
            try? (data + Data("\n".utf8)).write(to: url)
        }
        recorded += 1
    }
}

struct PostureProbeOverlay: View {
    let window: CGSize
    let insets: EdgeInsets
    let hinge: HingeReading?
    let layout: WindowLayout
    @Environment(\.horizontalSizeClass) private var hClass
    @Environment(\.verticalSizeClass) private var vClass
    @State private var probe = PostureProbe.shared

    private static let labels = ["folded", "half-open", "open-landscape", "open-portrait", "tent"]

    var body: some View {
        if probe.visible {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines, id: \.self) { Text($0) }
                HStack(spacing: 6) {
                    ForEach(Self.labels, id: \.self) { label in
                        Button(label) { probe.record(label, snapshot) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                    }
                }
                HStack {
                    Text("recorded: \(probe.recorded)")
                    Spacer()
                    Button("Hide") { probe.visible = false }.controlSize(.mini)
                }
            }
            .font(.system(size: 10, design: .monospaced))
            .padding(8)
            .background(.black.opacity(0.75), in: .rect(cornerRadius: 8))
            .foregroundStyle(.white)
            .padding(.top, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var lines: [String] {
        let s = snapshot
        return [
            "hinge \(s["hinge"]!) angle \(s["angleDeg"]!)°",
            "window \(s["window"]!) insets \(s["insets"]!) uikit \(s["uikitInsets"]!)",
            "screen \(s["screen"]!) native \(s["nativeScreen"]!)",
            "sizeClass h=\(s["hClass"]!) v=\(s["vClass"]!) iface=\(s["interfaceOrientation"]!)",
            "device \(s["deviceOrientation"]!) gravity \(s["gravity"]!)",
            "layout \(s["layout"]!)",
        ]
    }

    private var snapshot: [String: String] {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let screen = scene?.screen
        func size(_ s: CGSize) -> String { "\(Int(s.width))x\(Int(s.height))" }
        let angle = hinge?.angle.map { String(format: "%.1f", $0 * 180 / .pi) } ?? "-"
        let g = probe.gravity.map { String(format: "%.2f,%.2f,%.2f", $0.x, $0.y, $0.z) } ?? "-"
        return [
            "hinge": hinge.map { "\($0.status)" } ?? "none",
            "angleDeg": angle,
            "window": size(window),
            "insets": String(format: "t%.0f l%.0f b%.0f r%.0f", insets.top, insets.leading, insets.bottom,
                             insets.trailing),
            "uikitInsets": scene?.keyWindow.map {
                let i = $0.safeAreaInsets
                return String(format: "t%.0f l%.0f b%.0f r%.0f", i.top, i.left, i.bottom, i.right)
            } ?? "-",
            "screen": screen.map { size($0.bounds.size) } ?? "-",
            "nativeScreen": screen.map { size($0.nativeBounds.size) } ?? "-",
            "hClass": "\(hClass.map { "\($0)" } ?? "-")",
            "vClass": "\(vClass.map { "\($0)" } ?? "-")",
            "interfaceOrientation": scene.map { Self.name($0.effectiveGeometry.interfaceOrientation) } ?? "-",
            "deviceOrientation": Self.name(UIDevice.current.orientation),
            "gravity": g,
            "layout": "\(layout.shell)\(layout.tabletop ? "+tabletop" : "")\(layout.tent ? "+tent" : "")",
        ]
    }

    private static func name(_ o: UIInterfaceOrientation) -> String {
        switch o {
        case .portrait: "portrait"
        case .portraitUpsideDown: "portraitUpsideDown"
        case .landscapeLeft: "landscapeLeft"
        case .landscapeRight: "landscapeRight"
        default: "unknown"
        }
    }

    private static func name(_ o: UIDeviceOrientation) -> String {
        switch o {
        case .portrait: "portrait"
        case .portraitUpsideDown: "portraitUpsideDown"
        case .landscapeLeft: "landscapeLeft"
        case .landscapeRight: "landscapeRight"
        case .faceUp: "faceUp"
        case .faceDown: "faceDown"
        default: "unknown"
        }
    }
}
#endif
