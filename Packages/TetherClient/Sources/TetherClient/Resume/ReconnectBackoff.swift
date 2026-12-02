import Foundation

/// AD-5 foreground reconnect pacing: the first attempt runs at once, then waits start at 0.1 s and double up to 5 s,
/// each scaled by a random factor in ±20 % (so many devices never retry in step).
public struct ReconnectBackoff: Sendable {
    public var initial: Duration
    public var cap: Duration
    public var jitter: Double
    private let random: @Sendable () -> Double

    /// - Parameter random: uniform in 0…1 (tests pass a fixed value).
    public init(initial: Duration = .milliseconds(100), cap: Duration = .seconds(5), jitter: Double = 0.2,
                random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) }) {
        self.initial = initial
        self.cap = cap
        self.jitter = jitter
        self.random = random
    }

    /// The wait before attempt `attempt` (0 is the immediate first attempt).
    public func delay(beforeAttempt attempt: Int) -> Duration {
        guard attempt > 0 else { return .zero }
        var base = initial
        for _ in 1..<attempt where base < cap {
            base *= 2
        }
        base = min(base, cap)
        let factor = 1 + jitter * (2 * random() - 1)
        return base * factor
    }
}
