import Foundation
import Network
import Synchronization
import TetherCore
import TetherTransport

/// Happy-eyeballs dialling of a host's addresses (AD-5): the next attempt starts `stagger` after the previous one,
/// the first mutual-TLS handshake that completes with the pinned SPKI wins, the attempts still in flight are
/// cancelled at once, and any later winner is closed. A host whose certificate does not match `hostPin` fails in the
/// handshake, before any byte is sent (INV-3).
public enum AddressRace {
    public static let stagger: Duration = .milliseconds(250)

    /// Dials `addresses` (in order) on `port`, then `services` (Bonjour services already matched to this host).
    /// Throws the last handshake error when none succeeds.
    public static func connect(addresses: [String], port: UInt16, services: [NWEndpoint] = [],
                               identity: TLSIdentity, hostPin: Data, stagger: Duration = AddressRace.stagger,
                               timeout: Duration = .seconds(10)) async throws(TLSTransportError) -> TLSConnection {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw .handshake("invalid port \(port)") }
        let endpoints = addresses.map { NWEndpoint.hostPort(host: NWEndpoint.Host($0), port: nwPort) } + services
        return try await connect(endpoints: endpoints, identity: identity, hostPin: hostPin, stagger: stagger,
                                 timeout: timeout)
    }

    /// Dials `endpoints` in order, `stagger` apart; the first pinned handshake wins.
    public static func connect(endpoints: [NWEndpoint], identity: TLSIdentity, hostPin: Data,
                               stagger: Duration = AddressRace.stagger,
                               timeout: Duration = .seconds(10)) async throws(TLSTransportError) -> TLSConnection {
        guard !endpoints.isEmpty else { throw .handshake("no address to dial") }
        let race = Race(attempts: endpoints.count)
        do {
            // Cancelling the caller (the app went to the background) ends every attempt at once.
            return try await withTaskCancellationHandler {
              try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TLSConnection, any Error>) in
                race.install(continuation)
                for (index, endpoint) in endpoints.enumerated() {
                    race.add(index, Task {
                        if index > 0 {
                            try? await Task.sleep(for: stagger * index)
                        }
                        guard !race.isDecided, !Task.isCancelled else {
                            race.skipped()
                            return
                        }
                        do {
                            let connection = try await TLSClient.connect(to: endpoint, identity: identity,
                                                                         hostPin: hostPin, timeout: timeout)
                            race.won(connection, by: index)
                        } catch {
                            race.lost(error)
                        }
                    })
                }
              }
            } onCancel: {
                race.cancel()
            }
        } catch let error as TLSTransportError {
            throw error
        } catch {
            throw .handshake("\(error)")
        }
    }

    /// The shared outcome of one race.
    private final class Race: Sendable {
        private struct State {
            var continuation: CheckedContinuation<TLSConnection, any Error>?
            var decided = false
            var remaining: Int
            var lastError: TLSTransportError = .handshake("no address answered")
            var tasks: [Int: Task<Void, Never>] = [:]
        }

        private let state: Mutex<State>

        init(attempts: Int) {
            state = Mutex(State(remaining: attempts))
        }

        var isDecided: Bool { state.withLock { $0.decided } }

        /// Installs the caller's continuation; a race cancelled before that fails it at once.
        func install(_ continuation: CheckedContinuation<TLSConnection, any Error>) {
            let cancelled = state.withLock { state -> Bool in
                if state.decided { return true }
                state.continuation = continuation
                return false
            }
            if cancelled { continuation.resume(throwing: TLSTransportError.handshake("cancelled")) }
        }

        /// The caller was cancelled: every attempt ends, the caller gets an error, a later winner is closed.
        func cancel() {
            let (waiter, tasks) = state.withLock { state -> (CheckedContinuation<TLSConnection, any Error>?, [Task<Void, Never>]) in
                guard !state.decided else { return (nil, []) }
                state.decided = true
                defer { state.continuation = nil }
                return (state.continuation, Array(state.tasks.values))
            }
            for task in tasks { task.cancel() }
            waiter?.resume(throwing: TLSTransportError.handshake("cancelled"))
        }

        /// Registers attempt `index`; one added after the race was decided is cancelled at once.
        func add(_ index: Int, _ task: Task<Void, Never>) {
            let decided = state.withLock { state -> Bool in
                state.tasks[index] = task
                return state.decided
            }
            if decided { task.cancel() }
        }

        func won(_ connection: TLSConnection, by index: Int) {
            let (waiter, losers) = state.withLock { state -> (CheckedContinuation<TLSConnection, any Error>?, [Task<Void, Never>]) in
                state.remaining -= 1
                guard !state.decided else { return (nil, []) }
                state.decided = true
                defer { state.continuation = nil }
                return (state.continuation, state.tasks.filter { $0.key != index }.map(\.value))
            }
            if let waiter {
                // Attempts still dialling (or waiting their turn) end now, not at their timeout.
                for task in losers { task.cancel() }
                waiter.resume(returning: connection)
            } else {
                connection.close()
            }
        }

        func lost(_ error: any Error) {
            finishIfLast { state in
                state.lastError = (error as? TLSTransportError) ?? .handshake("\(error)")
            }
        }

        func skipped() {
            finishIfLast { _ in }
        }

        private func finishIfLast(_ update: (inout State) -> Void) {
            let outcome = state.withLock { state -> (CheckedContinuation<TLSConnection, any Error>, TLSTransportError)? in
                update(&state)
                state.remaining -= 1
                guard state.remaining == 0, !state.decided, let continuation = state.continuation else { return nil }
                state.decided = true
                state.continuation = nil
                return (continuation, state.lastError)
            }
            if let (continuation, error) = outcome {
                continuation.resume(throwing: error)
            }
        }
    }
}
