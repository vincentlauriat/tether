import Foundation
#if canImport(IOKit)
import IOKit.pwr_mgt
#endif
#if canImport(os)
import os
#endif
import Synchronization
import TetherCore

/// Something that can keep the Mac from idle-sleeping.
public protocol IdleSleepAssertion: Sendable {
    /// Takes the assertion; false when the system refused it.
    func acquire() -> Bool
    func release()
}

#if canImport(IOKit)
/// The platform's idle-sleep assertion: IOKit's on macOS.
public typealias SystemIdleSleepAssertion = IOPMIdleSleepAssertion

/// `IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep)` (AD-17). The display may still sleep; lid-closed
/// and battery-forced sleep are not overridden.
public final class IOPMIdleSleepAssertion: IdleSleepAssertion {
    public static let reason = "Tether: an agent is working or waiting for approval"
    private let assertion = Mutex<IOPMAssertionID?>(nil)

    public init() {}

    public func acquire() -> Bool {
        assertion.withLock { current in
            if current != nil { return true }
            var id = IOPMAssertionID(0)
            let status = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     Self.reason as CFString, &id)
            guard status == kIOReturnSuccess else { return false }
            current = id
            return true
        }
    }

    public func release() {
        assertion.withLock { current in
            if let id = current {
                IOPMAssertionRelease(id)
            }
            current = nil
        }
    }

    deinit {
        release()
    }
}

#else
/// The platform's idle-sleep assertion: none on Linux, where the host is a server that does not idle-sleep.
public typealias SystemIdleSleepAssertion = NoIdleSleepAssertion
#endif

/// An idle-sleep assertion that holds nothing (Linux hosts).
public final class NoIdleSleepAssertion: IdleSleepAssertion {
    public init() {}
    public func acquire() -> Bool { true }
    public func release() {}
}

/// AD-17: holds one idle-sleep assertion while at least one live session is `working` or `waiting_for_approval`,
/// and releases it `releaseDelay` (2 minutes) after the last one leaves those states. Fed from the registry's
/// `SessionUpdate` deltas; no timer runs unless a release is pending.
public final class IdleSleepPolicy: Sendable {
    public static let defaultReleaseDelay: Duration = .seconds(120)
    static let holdingStates: Set<AgentStateName> = [.working, .waitingForApproval]

    private let assertion: any IdleSleepAssertion
    private let releaseDelay: Duration
    private let state = Mutex<State>(State())
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "power")

    private struct State {
        var active: Set<WireID> = []
        var held = false
        var releaseGeneration: UInt64 = 0
        var releasePending = false
    }

    public init(assertion: any IdleSleepAssertion = SystemIdleSleepAssertion(),
                releaseDelay: Duration = IdleSleepPolicy.defaultReleaseDelay) {
        self.assertion = assertion
        self.releaseDelay = releaseDelay
    }

    /// Whether the assertion is held.
    public var isHeld: Bool { state.withLock { $0.held } }

    /// Applies one registry delta: its `agent_state`, or the session leaving (`exited`, `removed`).
    public func observe(_ update: SessionUpdate) {
        if update.state == .exited || update.removed == true {
            setState(nil, for: update.sessionID)
        } else if let agentState = update.agentState {
            setState(agentState, for: update.sessionID)
        }
    }

    /// Records `session`'s agent state (`nil`: gone).
    public func setState(_ agentState: AgentStateName?, for session: WireID) {
        let schedule: UInt64? = state.withLock { state in
            if let agentState, Self.holdingStates.contains(agentState) {
                state.active.insert(session)
            } else {
                state.active.remove(session)
            }
            if !state.active.isEmpty {
                state.releasePending = false
                state.releaseGeneration &+= 1
                if !state.held {
                    state.held = assertion.acquire()
                    if !state.held { logger.error("idle-sleep assertion refused") }
                }
                return nil
            }
            guard state.held, !state.releasePending else { return nil }
            state.releasePending = true
            state.releaseGeneration &+= 1
            return state.releaseGeneration
        }
        guard let generation = schedule else { return }
        let delay = releaseDelay
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            self?.releaseIfIdle(generation)
        }
    }

    private func releaseIfIdle(_ generation: UInt64) {
        state.withLock { state in
            guard state.releasePending, state.releaseGeneration == generation, state.active.isEmpty, state.held else { return }
            assertion.release()
            state.held = false
            state.releasePending = false
        }
    }

    /// Releases at once (daemon shutdown).
    public func releaseNow() {
        state.withLock { state in
            if state.held { assertion.release() }
            state = State()
        }
    }
}
