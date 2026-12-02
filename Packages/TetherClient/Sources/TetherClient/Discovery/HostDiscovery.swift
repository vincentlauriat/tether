import Foundation
import Network
import os
import Synchronization
import TetherCore

/// LAN discovery limited to paired hosts (AD-5, AD-19): browses `_tether._tcp` and keeps, per paired `host_id`, the
/// service whose TXT `id` names it. Services of other hosts are never dialled; a kept service is dialled with the
/// host's SPKI pin like any stored address. Browse only while the app is in the foreground (AD-5).
public final class HostDiscovery: Sendable {
    private struct State {
        var browser: NWBrowser?
        var paired: Set<String> = []
        var found: [String: NWEndpoint] = [:]
    }

    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "fr.lauriat.tether.discovery")
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "discovery")

    public init() {}

    /// The Bonjour services of paired hosts, by `host_id`.
    public var endpoints: [String: NWEndpoint] {
        state.withLock { $0.found }
    }

    /// The service to add to `hostID`'s address race, if one was found.
    public func endpoint(for hostID: String) -> NWEndpoint? {
        state.withLock { $0.found[hostID] }
    }

    /// Starts (or retargets) browsing for `paired` host ids.
    public func start(paired: Set<String>) {
        let browser: NWBrowser? = state.withLock { state in
            state.paired = paired
            state.found = state.found.filter { paired.contains($0.key) }
            guard state.browser == nil, !paired.isEmpty else { return nil }
            let parameters = NWParameters()
            parameters.includePeerToPeer = false
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: TetherConstants.bonjourServiceType, domain: nil),
                                    using: parameters)
            state.browser = browser
            return browser
        }
        guard let browser else { return }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.update(results)
        }
        browser.stateUpdateHandler = { [weak self] browserState in
            if case .failed(let error) = browserState {
                self?.logger.notice("discovery stopped: \(String(describing: error), privacy: .public)")
            }
        }
        browser.start(queue: queue)
    }

    /// Stops browsing (background, AD-5) and forgets what was found.
    public func stop() {
        let browser = state.withLock { state -> NWBrowser? in
            defer {
                state.browser = nil
                state.found = [:]
            }
            return state.browser
        }
        browser?.cancel()
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        let services = results.map { result -> (NWEndpoint, [String: String]) in
            if case .bonjour(let record) = result.metadata { return (result.endpoint, record.dictionary) }
            return (result.endpoint, [:])
        }
        state.withLock { state in
            state.found = Self.pairedServices(services, paired: state.paired)
        }
    }

    /// The services whose TXT `id` is a paired host; the first one per host wins. Everything else is dropped unseen.
    public static func pairedServices(_ services: [(endpoint: NWEndpoint, txt: [String: String])],
                                      paired: Set<String>) -> [String: NWEndpoint] {
        var found: [String: NWEndpoint] = [:]
        for service in services {
            guard let hostID = HostServiceTXT.pairedHostID(in: service.txt, paired: paired),
                  found[hostID] == nil else { continue }
            found[hostID] = service.endpoint
        }
        return found
    }
}
