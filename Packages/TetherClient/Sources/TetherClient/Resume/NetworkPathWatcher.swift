import Foundation
import Network
import Synchronization

/// AD-5: a change of network path (Wi-Fi ↔ cellular, a VPN up or down, the network coming back) triggers an
/// immediate reconnect. Run only while the app is in the foreground; `stop()` on background.
public final class NetworkPathWatcher: Sendable {
    /// What counts as a different path: its status and the interfaces it can use.
    struct Signature: Equatable {
        var satisfied: Bool
        var interfaces: [String]
    }

    private struct State {
        var monitor: NWPathMonitor?
        var last: Signature?
    }

    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "fr.lauriat.tether.path")

    public init() {}

    /// Starts watching; `onChange(satisfied)` runs on the main actor for every change after the first report.
    public func start(onChange: @escaping @MainActor @Sendable (_ satisfied: Bool) -> Void) {
        let monitor: NWPathMonitor? = state.withLock { state in
            guard state.monitor == nil else { return nil }
            let monitor = NWPathMonitor()
            state.monitor = monitor
            state.last = nil
            return monitor
        }
        guard let monitor else { return }
        monitor.pathUpdateHandler = { [weak self] path in
            let signature = Signature(satisfied: path.status == .satisfied,
                                      interfaces: path.availableInterfaces.map { "\($0.type):\($0.name)" })
            guard let self, self.changed(to: signature) else { return }
            Task { @MainActor in onChange(signature.satisfied) }
        }
        monitor.start(queue: queue)
    }

    public func stop() {
        let monitor = state.withLock { state -> NWPathMonitor? in
            defer {
                state.monitor = nil
                state.last = nil
            }
            return state.monitor
        }
        monitor?.cancel()
    }

    /// True when `signature` differs from the previous report (the first report only sets the baseline).
    func changed(to signature: Signature) -> Bool {
        state.withLock { state in
            defer { state.last = signature }
            guard let last = state.last else { return false }
            return last != signature
        }
    }
}
