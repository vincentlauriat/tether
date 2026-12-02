import SwiftUI
import UIKit
import VisionKit

/// The camera QR scanner (VisionKit `DataScannerViewController`, no third-party code). Reports each QR payload once.
struct QRScannerView: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    static var isAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    func makeUIViewController(context: Context) -> UIViewController {
        guard Self.isAvailable else {
            let host = UIHostingController(rootView: ContentUnavailableView(
                "No camera", systemImage: "camera.metering.unknown",
                description: Text("This device can't scan codes.")))
            return host
        }
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                qualityLevel: .balanced, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
        (controller as? DataScannerViewController)?.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan) }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onScan: (String) -> Void
        private var reported = false

        init(onScan: @escaping (String) -> Void) {
            self.onScan = onScan
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in items {
                guard !reported, case .barcode(let code) = item, let payload = code.payloadStringValue else { continue }
                reported = true
                scanner.stopScanning()
                onScan(payload)
            }
        }
    }
}
