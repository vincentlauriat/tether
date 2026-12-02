import SwiftUI
import TetherUI
import UIKit

/// Reads the device's hinge into the window's navigation (story 2.7): an invisible view carrying a
/// `UIHingeInteraction` (iOS 27.1). The handler gets the current hinge at once and on every change, and `nil` when
/// the view leaves a hierarchy that has a hinge (every device but a foldable): the window then has no hinge reading
/// and keeps the normal layout. On iOS 27.0 nothing is added.
struct HingeObserver: UIViewRepresentable {
    let onChange: @MainActor (HingeReading?) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        if #available(iOS 27.1, *) {
            let report = onChange
            view.addInteraction(UIHingeInteraction { _, update in
                report(update.hinge.map(Self.reading))
            })
        }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}

    @available(iOS 27.1, *)
    private static func reading(_ hinge: UIHinge) -> HingeReading {
        let status: HingeStatus = switch hinge.status {
        case .closed: .closed
        case .partiallyOpen: .partiallyOpen
        case .fullyOpen: .fullyOpen
        default: .unknown
        }
        return HingeReading(status: status, angle: Double(hinge.angle))
    }
}
