import Foundation
import Synchronization
import TetherCore
import TetherTransport

/// Happy-eyeballs dialling of a host's addresses (AD-5): the next attempt starts `stagger` after the previous one,
/// the first mutual-TLS handshake that completes with the pinned SPKI wins, and every later winner is closed.
/// A host whose certificate does not match `hostPin` fails in the handshake, before any byte is sent (INV-3).
public enum AddressRace {
    public static let stagger: Duration = .milliseconds(250)

    /// Dials `addresses` (in order) on `port`. Throws the last handshake error when none succeeds.
    public static func connect(addresses: [String], port: UInt16, identity: TLSIdentity, hostPin: Data,
                               stagger: Duration = AddressRace.stagger,
                               timeout: Duration = .seconds(10)) async throws(TLSTransportError) -> TLSConnection {
        guard !addresses.isEmpty else { throw .handshake("no address to dial") }
        let race = Race(attempts: addresses.count)
        do {
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TLSConnection, any Error>) in
                race.install(continuation)
                for (index, address) in addresses.enumerated() {
                    Task {
                        if index > 0 {
                            try? await Task.sleep(for: stagger * index)
                        }
                        guard !race.isDecided else {
                            race.skipped()
                            return
                        }
                        do {
                            let connection = try await TLSClient.connect(host: address, port: port, identity: identity,
                                                                         hostPin: hostPin, timeout: timeout)
                            race.won(connection)
                        } catch {
                            race.lost(error)
                        }
                    }
                }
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
        }

        private let state: Mutex<State>

        init(attempts: Int) {
            state = Mutex(State(remaining: attempts))
        }

        var isDecided: Bool { state.withLock { $0.decided } }

        func install(_ continuation: CheckedContinuation<TLSConnection, any Error>) {
            state.withLock { $0.continuation = continuation }
        }

        func won(_ connection: TLSConnection) {
            let waiter = state.withLock { state -> CheckedContinuation<TLSConnection, any Error>? in
                state.remaining -= 1
                guard !state.decided else { return nil }
                state.decided = true
                defer { state.continuation = nil }
                return state.continuation
            }
            if let waiter {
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
